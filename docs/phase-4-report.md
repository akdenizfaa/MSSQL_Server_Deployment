# PHASE 4 – SQL Server kurulumu

**Tarih:** 2026-12-04 / 05
**Durum:** Mock (60/60) ve **gerçek lab** testlerinden geçti: 2019, 2022 ve 2025 temiz sunucuya kuruldu, tekrar çalıştırma idempotent, reboot sonrası servisler kendiliğinden açılıyor. **Onay bekleniyor (PR).**

## 1. Kararlar (kullanıcı)

| Konu | Karar |
|---|---|
| Servis hesabı | gMSA. Domain başına iki tane: nonprod `srv_T<DOM>SQLGMSA`, prod `srv_P<DOM>SQLGMSA` (15 karakteri aşarsa "SQL" çıkarılır). Engine, Agent ve SSIS aynı gMSA ile çalışır. **Otomasyon hesap oluşturmaz**, sadece doğrular |
| Özellikler | SQLENGINE (+Agent), IS, BC, CONN, SDK, SNAC_SDK, DQC; sürümde olmayanlar çıkarılır |
| Collation | Her kurulumda operatör girer (default `Turkish_CI_AS`); setup'tan önce sürüm listesine karşı doğrulanır |
| Kimlik doğrulama | Mixed mode. sa şifresi survey'den gelir; kurulumdan sonra `sa` → `maximus` |
| Sysadmin | Domain DBA grubu (`<DOM>\GT_SQLTeam`) + Ansible hesabı |
| Medya temizliği | Prod: başarılı kurulumdan sonra silinir; nonprod: kalır |
| Inventory | Domain başına iki inventory: `inventories/<domain>/{nonprod,prod}` |
| Lab edition | Developer |
| Reboot | Kurulum sırasında gerekiyorsa sunucu yeniden başlatılır |
| Servis başlatma türü | Engine, Agent ve SSIS: **Automatic (Delayed Start)** |

## 2. Mimari kararlar

**gMSA kontrolü ve setup `become: SYSTEM` ile çalışır.** WinRM ağ oturumunun Kerberos bileti AD'ye aktarılamaz (double-hop). Bu yüzden gMSA kontrolü yanlış olarak "kullanılamaz" döndü. SYSTEM, AD'ye bilgisayar hesabıyla bağlanır; gMSA şifresini okuma yetkisi de bilgisayar hesabındadır. Setup da gMSA'yı ve AD gruplarını doğruladığı için SYSTEM ile çalışır.
Alternatifler: CredSSP (şifre hedef sunucuya gider) ve Kerberos delegation (Faz 3'te reddedildi). İkisi de ek risk getirir; `become` ise ek yetki ya da şifre istemez.

**gMSA kontrolü RSAT kurmadan yapılır.** `NetIsServiceAccount` (`Test-ADServiceAccount`'un kullandığı Windows API'si) kullanılır; hedef sunucuya ek bir bileşen kurulmaz.

**CU slipstream.** Faz 3'te hazırlanan CU klasörü `UPDATESOURCE` ile setup'a verilir. RTM ve CU tek bir setup çalıştırmasında kurulur; arada reboot yoktur.

**sa şifresi dosyaya yazılmaz.** ConfigurationFile.ini'de sır bulunmaz; sa şifresi `sensitive_parameters` ile yalnızca setup komut satırına gider. SQL setup kendi loglarında şifreyi maskeler.

**Reboot kuralı.**
- Yeni sunucuda setup'tan önce veya sonra bekleyen bir reboot varsa sunucu yeniden başlatılır.
- Instance zaten kuruluysa sunucu **asla** yeniden başlatılmaz; sadece WARN verilir. Çalışan bir SQL sunucusu otomasyonla kapanmamalı.

**Kurulum sonrası adımlar Ansible hesabıyla, Windows auth üzerinden yapılır.** Bağlantı yereldir, double-hop olmaz. `maximus` şifresi job'larda taşınmaz.

## 3. Dosyalar

| Dosya | Ne |
|---|---|
| `inventories/<domain>/{nonprod,prod}` + `_template` | Domain/ortam değerleri (gMSA, DBA grubu, medya, temizlik) |
| `playbooks/group_vars/all/sql_defaults.yml` | Ortak bağlantı ayarları ve kurumsal standartlar |
| `playbooks/group_vars/all/sql_version_matrix.yml` | `features_supported`, `setup_folder`, `is_service` |
| `roles/sql_install/` | `resolve.yml` (controller), `Test-SqlInstallTarget.ps1`, `Invoke-SqlSetup.ps1`, `Set-SqlPostInstall.ps1`, `collations/<ver>.txt` |
| `playbooks/03_install.yml` | Uçtan uca: bağlantı → precheck → medya → kurulum. `set_stats` ile `sql_install_summary` artifact'ı |
| `aap/surveys/03_install.json` | Sürüm, CU, instance, collation, sa şifresi (`password` alanı) |
| `lab/windows/Initialize-LabSqlAccounts.ps1` | Lab'e özel, bir defalık AD nesneleri (KDS root key, gMSA T/P, gruplar) |
| `roles/sql_precheck` | PC-030 artık hedefin durumuna bakıyor: instance kuruluysa WARN; kurulum adımı reboot yapacaksa INFO |

Klasör yerleşimi (**Assumption/Default**, IR-17): `D:\SQLData`, `L:\SQLLog`, `T:\TempDB`, `D:\SQLBackup`; system DB kökü `D:\`.

## 4. Lab sonuçları (SQLTSTN01, WS2022, gMSA `LAB\srv_TLabSQLGMSA$`)

| Sürüm | Paket | Build (IN-101) | Edition | Özellikler | Sonuç |
|---|---|---|---|---|---|
| 2025 | CU11 | 17.0.5065.9 | Enterprise Developer | SQLENGINE, IS | ✅ 22 PASS |
| 2022 | CU28 | 16.0.4325.4 | Developer | SQLENGINE, IS, DQC | ✅ 22 PASS (temiz sunucu, ilk denemede) |
| 2019 | CU32 + KB5132745 | 15.0.4510.2 | Developer (`22222-…` anahtarıyla doğrulandı) | 7 özelliğin tamamı | ✅ 24 PASS |

Üç sürümde de doğrulananlar:
- Collation `Turkish_CI_AS`, Mixed mode.
- sysadmin: DBA grubu ve Ansible hesabı; `sa` → `maximus`.
- Engine, Agent ve SSIS gMSA ile Running.
- Instant file initialization açık.
- Yollar ve tempdb yerleşimi standarda uygun.

Ek testler:
- **Idempotency:** Aynı job ikinci kez çalıştırıldı (2025). Setup atlandı, `changed=0`.
- **Reboot:** Delayed Start ayarından sonra (2019) SQLTSTN01 yeniden başlatıldı; servisler kendiliğinden açıldı, `changed=0`.

### Lab'de bulunan ve düzeltilen hatalar
| # | Belirti | Neden | Düzeltme |
|---|---|---|---|
| 1 | IN-004 "output hidden" | Şifre kontrolü `no_log` altındaydı, hata mesajı da gizlendi | Sağlanmayan kural ayrı hesaplanıp şifre gösterilmeden yazılıyor |
| 2 | IN-005 gMSA kullanılamaz | WinRM double-hop | `become: SYSTEM` |
| 3 | Setup 0x851A0008, nedeni görünmüyordu | — | Summary.txt'teki hata metni rapora ekleniyor |
| 4 | `INSTALLSQLDATADIR` geçersiz karakter | INI'de `"D:\"`: kapanış tırnağından önceki `\` tırnağı kaçırıyor | Sondaki `\` ikileniyor |
| 5 | Setup 0 döndü, ama bekleyen reboot kaldı | CU, Windows'ta bekleyen dosya işlemleri bıraktı | Setup sonrası Windows'un reboot işaretleri de kontrol ediliyor |
| 6 | Reboot sonrası engine Stopped/Automatic (2019) | Açılışta gMSA zamanlaması (kesinleşmedi) | Delayed Start; kurulum sonrası adım çalışmayan Automatic servisi başlatıyor; tanı için SCM kayıtları ve ERRORLOG |

## 5. Collation listeleri
`roles/sql_install/files/collations/`:
- 2019: 5508
- 2022: 5508 (2019 ile birebir aynı)
- 2025: 5540 (+32 `Chinese_*_160_*_UTF8`)

Yeni bir sürüm eklenirse ilk kurulum listeyi üretir (IN-118).

## 6. Riskler / açık konular

| # | Konu | Öneri |
|---|---|---|
| R-1 | `22222-…` Developer anahtarı topluluk kaynağından geliyor, Microsoft dokümanında yok | Lab'de çalıştı (IN-102). Prod'da lisanslı medya kendi edition'ıyla kurulur; anahtar sadece lab inventory'sinde |
| R-2 | Engine'in 2019'da reboot sonrası kendiliğinden başlamamasının kök nedeni kesinleşmedi | Delayed Start ile çözüldü ve test edildi; prod'da ilk reboot'ları izlemek gerekiyor |
| R-3 | Prod'da `fail_on_warning` açık: kurulu sunucuda tekrar çalıştırmada PC-030/PC-032 WARN'ları job'u durdurur | Bilinçli, muhafazakâr davranış; prod'da tekrar çalıştırma istisnai bir durum |
| R-4 | sa şifresi setup çalıştığı süre boyunca komut satırında; sunucudaki yerel adminler süreç listesinde görebilir | SQL setup loglarında maskeleniyor; alternatif (şifreyi dosyaya yazmak) daha riskli |
| R-5 | Named instance'ta statik port yapılandırılmıyor | Faz 5 (konfigürasyon) |

## 7. Information Required
- **IR-16:** 10 domainin NetBIOS adları, kısa adları ve gMSA / DBA grubu listesi. Prod'a çıkarken dışarıdan verilecek.
- **IR-17:** Kurumsal klasör adı standardı (şimdilik `SQLData`, `SQLLog`, `TempDB`, `SQLBackup`).
- **IR-1:** Domain bazında medya paylaşımı ve medya hesabı.
