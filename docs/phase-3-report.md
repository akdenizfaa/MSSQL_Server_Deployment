# PHASE 3 – Offline kurulum medyası

**Tarih:** 2026-12-03
**Durum:** Mock testlerden ve **gerçek lab ortamında** geçti: 2025 RTM (+ idempotency), 2019/2022/2025 `latest` CU. **Onay bekleniyor (PR).**

## 1. Alınan kararlar

| Konu | Karar | Kaynak |
|---|---|---|
| D-1 Medya erişimi (double-hop) | **Ayrı salt-okuma medya hesabı.** Kerberos delegasyonu açılmaz | Kullanıcı |
| IR-15 CU politikası | **Operatör hangi CU'nun kurulacağını seçer** (`latest`, `RTM` veya katalogdaki belirli CU) | Kullanıcı |
| Medya kopyalama | ISO ve CU hedefe **yerel** kopyalanır, kurulum yerelden yapılır | Mimari (aşağıda) |

## 2. Mimari kararlar

**Neden delegasyon değil de medya hesabı?** Delegasyon (CredSSP veya unconstrained/constrained delegation) Ansible
hesabının kimliğini hedef sunucuya devreder. Hedef ele geçirilirse bu kimlik başka sunuculara karşı da kullanılabilir.
Medya hesabının ise yalnızca bir paylaşımda Read yetkisi vardır. Bu hesap AD ekibinden SPN/delegasyon değişikliği
gerektirmez ve workgroup dosya sunucularında da çalışır.

**Neden yerel kopya?** SQL setup ağ paylaşımından da çalışabilir. Ancak:

- uzun süren bir kurulumda ağ kesintisi kurulumu yarıda bırakır;
- setup'ı çalıştıran kimliğin (SYSTEM veya servis) de paylaşıma erişmesi gerekir, bu da yine double-hop sorunudur;
- yerel kopya hash ile doğrulanır ve kurulum, doğrulanmış dosyayla yapılır.

**Neden mount-doğrula-dismount?** Faz 3, yanlış ISO'yu (ör. 2022 seçilip 2019 ISO'su tanımlanmışsa) kurulumdan
önce yakalar (MD-014). ISO bu fazda hiçbir zaman bağlı bırakılmaz. Faz 4 aynı script'in `Mount` modunu
`block/always` içinde kullanacak.

**CU slipstream (Faz 4 için hazırlık):** Seçilen paket `C:\SQLMedia\<ver>\Updates\<id>\` klasörüne tek başına konur.
Faz 4'te setup `/UPDATEENABLED=True /UPDATESOURCE=<o klasör>` ile çalışacak. RTM seçilirse `/UPDATEENABLED=False`.
Klasörde başka paket olmadığı için setup'ın başka bir CU seçme ihtimali yoktur.

## 3. Değişen / yeni dosyalar

| Dosya | Ne | Neden |
|---|---|---|
| `playbooks/group_vars/all/sql_update_catalog.yml` | **Yeni.** 2019/2022/2025 CU kataloğu (KB, build, file_version, dosya adı, `latest`) | CU seçimi veriyle yönetilir, koda dokunulmaz |
| `roles/sql_media/` | **Yeni rol.** `resolve.yml` (controller doğrulama), `main.yml`, `mount.yml` / `unmount.yml` (Faz 4 için) | |
| `roles/sql_media/files/Sync-SqlMedia.ps1` | Paylaşımı medya hesabıyla bağlar, kopyalar, SHA256 / imza / sürüm doğrular (MD-002..011) | Tek çağrı, tek bağlantı |
| `roles/sql_media/files/Mount-SqlMedia.ps1` | Verify / Mount / Dismount modları (MD-012..015) | Faz 4'te tekrar kullanılır |
| `playbooks/02_media.yml` | Bağlantı + medya, özet, `set_stats` artifact `sql_media_summary` | AAP workflow'da install node'u bunu okur |
| `aap/surveys/02_media.json` | Sürüm + **SQL Server güncellemesi (CU)** seçimi | IR-15 |
| `aap/credential_types/sql_media_share.yml` | AAP custom credential type (D-1) | Şifre AAP'te şifreli, job çıktısında yok |
| `inventories/*/group_vars/sql_targets.yml` | `sql_media_share`, `sql_media_iso`, `sql_media_require_checksum` (UAT/PROD: true) | Medya ortama özel (lisanslı ISO farklı) |
| `roles/sql_connection/tasks/detect_transport.yml` | Port probe: `ignore_errors` → `failed_when: false` + `check_mode: false` | Recap'teki `ignored=1` kalktı; `--check` ile artık çalışıyor (önceden CN-003 FAIL veriyordu) |
| `lab/host/New-LabMediaShare.ps1` | AKDENIZF: `SQLSetup$` paylaşımı, `svc_sqlmedia`, firewall, `Updates\` klasörleri, SHA256SUMS | Lab |
| `lab/controller/run.sh` | `02` + medya şifresini sorar (`/dev/shm`, mode 600, çıkışta silinir) | Şifre komut satırında / diskte görünmez |
| `tests/` | `Sync-SqlMedia.Mock.ps1` (gerçek script, 8 senaryo), Ansible akışında 12 medya senaryosu, survey↔katalog tutarlılığı, tüm `.ps1` parse | |

## 4. Parametreler

| Değişken | Default | Nerede | Not |
|---|---|---|---|
| `sql_version` | — (zorunlu) | survey | |
| `sql_update` | `latest` | survey | `latest` \| `RTM` \| `<ver>-CU<n>` |
| `sql_media_share` | `""` | inventory | Boşsa job durur (**IR-1**) |
| `sql_media_iso` | `{}` | inventory | Sürüm başına `file` + `sha256` |
| `sql_media_require_checksum` | false (dev/test/lab), true (uat/prod) | inventory | |
| `sql_media_share_username/password` | `""` | AAP credential | İkisi boşsa oturum kimliği (sadece delegasyon varsa çalışır) |
| `sql_media_staging_root` | `C:\SQLMedia` | role default | **Assumption:** C:'de yer var (MD-005 kontrol eder). **Neden:** D/L/T veri diskleri, standart dışı kullanılmaz |
| `sql_media_free_space_margin_gb` | 2 | role default | |

## 5. Microsoft'tan doğrulanan CU bilgileri (2026-12-04)

| Katalog kaydı | KB | Build | Dosya | Yayın |
|---|---|---|---|---|
| 2019-CU32 | KB5054833 | 15.0.4430.1 | SQLServer2019-KB5054833-x64.exe | 2025-02-27 |
| 2019-CU32-KB5128494 | KB5128494 | 15.0.4500.2 | SQLServer2019-KB5128494-x64.exe | 2026-10-13 |
| **2019-CU32-KB5132745** (latest) | KB5132745 | 15.0.4510.2 | SQLServer2019-KB5132745-x64.exe | 2026-11-10 |
| 2022-CU27 | KB5104824 | 16.0.4295.3 | SQLServer2022-KB5104824-x64.exe | 2026-09-15 |
| **2022-CU28** (latest) | KB5125472 | 16.0.4325.4 | SQLServer2022-KB5125472-x64.exe | 2026-11-12 |
| 2025-CU10 | KB5125471 | 17.0.5035.5 | SQLServer2025-KB5125471-x64.exe | 2026-10-22 |
| **2025-CU11** (latest) | KB5129223 | 17.0.5065.9 | SQLServer2025-KB5129223-x64.exe | 2026-11-12 |

SQL Server 2019 için CU32 son CU'dur. Sonrasında yalnızca CU32 tabanlı güvenlik güncellemeleri (GDR) çıkıyor.
SQL Server 2019 için CU32 son CU'dur; sonrasında CU32 tabanlı aylık güvenlik güncellemeleri çıkıyor
(ad şeması `<ver>-CU<n>-<KB>`). **Düzeltme (2026-12-04):** ilk taslakta "Microsoft CU için SHA256
yayınlamıyor" yazılmıştı; yanlış. KB sayfalarının "File hash information" tablosunda var. Tüm kayıtlara
SHA256 eklendi; MD-011 artık gerçek hash karşılaştırması yapıyor, katalogda hash yoksa WARN veriyor.

## 6. Test sonuçları

**Mock (bu ortam):** `tests/run_mock_tests.sh` → 31/31 PASS. Kapsam:

- PowerShell: kopyalama, ikinci çalıştırmada kopyalamama, hash uyuşmazlığı, eksik CU, RTM, `-WhatIf`, erişilemeyen paylaşım.
- Ansible: 4 başarılı senaryo; 8 hata senaryosu (çapraz sürüm CU, bilinmeyen CU, sürüm yok, şifre eksik, dosya yok, yanlış ISO, zorunlu hash); `--check`.
- Şifrenin hiçbir job çıktısında geçmediği; `latest`'in KB5125472'ye çözüldüğü; survey ile kataloğun tutarlı olduğu.

`ansible-lint` production profili ve `yamllint` temiz.

**Gerçek lab (2026-12-03):** SQLTSTN01 (WS2022, Kerberos/HTTP 5985), `sql_version=2025`, `sql_update=RTM`,
paylaşım `\\192.168.100.1\SQLSetup$` (`AKDENIZF\svc_sqlmedia`, `lab/host/New-LabMediaShare.ps1` ile kuruldu).

| Çalıştırma | Sonuç | MD-006 | Recap |
|---|---|---|---|
| 1 | PASSED (PASS=10, SKIPPED=1 – CU yok) | `copied` (1.18 GB → `C:\SQLMedia\2025\`) | `changed=1 failed=0 ignored=0` |
| 2 | PASSED | `present` (kopyalanmadı) | `changed=0` → **idempotent** |

- MD-002: ayrı medya hesabıyla erişim (D-1) gerçek ortamda çalıştı; double-hop sorunu yok.
- MD-007: ISO SHA256 inventory'deki değerle eşleşti.
- MD-014: setup.exe `17.0.1000.7`, katalogdaki 2025 `rtm_build` ile aynı.
- MD-015: ISO dismount edildi.
- `ignored=0`: Faz 1 port probe düzeltmesi gerçek ortamda da doğrulandı.
- Lab hazırlığında bulunan hata: `New-LocalUser -Description` en fazla 48 karakter (düzeltildi, `4a7719b`).

**CU'lu gerçek lab testi (2026-12-04)**: `sql_update=latest`, paketler operatör tarafından indirildi.

| Sürüm | Paket | MD-009 imza | MD-010 paket sürümü | MD-011 SHA256 (KB ile) | MD-014 setup.exe | Sonuç |
|---|---|---|---|---|---|---|
| 2019 | 2019-CU32-KB5132745 | Valid / Microsoft | 15.0.4510.2 | 98B54010… ✅ | 15.0.2000.5 | PASSED 15/15 |
| 2022 | 2022-CU28 (KB5125472) | Valid / Microsoft | 16.0.4325.4 | 0C0FDE78… ✅ | 16.0.1000.6 | PASSED |
| 2025 | 2025-CU11 (KB5129223) | Valid / Microsoft | 17.0.5065.9 | 7BA23981… ✅ | 17.0.1000.7 | PASSED (ISO `present`, sadece CU kopyalandı) |

- **R-4 kapandı:** paket exe'sinin dosya ve ürün sürümü ürün build'ini taşıyor (ör. `file=16.0.4325.4`). MD-010 doğru alanı okuyor.
- setup.exe sürümleri katalogdaki `rtm_build` değerleriyle aynı.
- SQLTSTN01'de `C:\SQLMedia\<ver>` altında 3 ISO + 3 paket hazır (Faz 4 bunları kullanacak).

## 7. Riskler / açık konular

| # | Konu | Etki | Öneri |
|---|---|---|---|
| R-1 | 1219 "multiple connections": hedefte aynı dosya sunucusuna farklı kimlikle açık bir bağlantı varsa | MD-002 FAIL (açıklamalı) | Kurumsal sunucularda nadir; mesaj çözümü söylüyor |
| R-2 | Staging medyası C:'de kalır (~1.5–2.5 GB / sürüm) | Disk | Faz 4'te `sql_media_cleanup_after_install` (default true) önerilecek |
| R-3 | Lab: Evaluation/Developer medya | Faz 4 edition/PID | **Karar (2026-12-04): lab = Developer edition.** 2019 Eval ISO'su ücretsiz Developer seçimine izin verir; Faz 4'te parametreyle sabitlenecek |
| R-4 | ~~MD-010 paket sürüm alanı~~ | — | **Kapandı:** 3 gerçek pakette doğrulandı |
| IR-1 | DEV/TEST/UAT/PROD medya paylaşımı ve medya hesabı | 02_media bu ortamlarda çalışmaz | Bilgi bekleniyor |
