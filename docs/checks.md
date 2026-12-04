# Kontrol kataloğu

Status: **PASS** · **WARN** (devam edilebilir; PROD'da `sql_precheck_fail_on_warning: true` ile durdurur) · **FAIL** (host durur) · **SKIPPED** · **INFO**

## Faz 1 – Bağlantı (`sql_connection`)

| ID | Kontrol | FAIL/WARN koşulu | Neden önemli |
|---|---|---|---|
| CN-001 | Hedef adı FQDN | IP veya kısa ad → FAIL | Kerberos SPN `HTTP/<fqdn>` ile eşleşir |
| CN-002 | Controller'dan DNS çözümleme | Çözülemiyor → FAIL | EE/controller DNS |
| CN-003 | WinRM portu | 5986/5985 kapalı → FAIL; HTTP seçildi → INFO | Transport otomatik seçilir |
| CN-004 | WinRM oturumu (win_ping) | Bağlanamıyor → FAIL | Kerberos/credential/sertifika |
| CN-005 | Kimlik doğrulama protokolü | Kerberos değil → FAIL | NTLM'de double-hop yok |
| CN-006 | Yerel admin (elevated) | Değil → FAIL | SQL setup admin ister |
| CN-007 | Domain üyeliği | Değil → FAIL | Kerberos modeli |
| CN-008 | Hostname = inventory adı | Farklı → WARN | CNAME / yanlış sunucu |
| CN-009 | Saat farkı | >60 sn WARN, >300 sn FAIL | Kerberos toleransı 5 dk |
| CN-010 | Uzak ortam | INFO | OS, PS sürümü, listener'lar |
| CN-011 | Medya paylaşımı erişimi | Erişim yok → WARN; tanımsız → SKIPPED | Double-hop (D-1) teşhisi |

## Faz 2 – Precheck (`sql_precheck`)

Gereksinimler seçilen `sql_version` (2019 | 2022 | 2025) için `playbooks/group_vars/all/sql_version_matrix.yml`'den gelir.

| ID | Kontrol | FAIL/WARN koşulu | Kaynak |
|---|---|---|---|
| PC-001 | Desteklenen OS (seçilen SQL sürümü için) | Build matriste yok → FAIL | Microsoft |
| PC-002 | Product type | Workstation → FAIL; DC → FAIL (`allow_domain_controller` ile WARN) | Microsoft |
| PC-003 | Mimari | x64 değil → FAIL | Microsoft |
| PC-004 | Installation type | INFO (Server / Server Core) | — |
| PC-005 | .NET Framework | 2022/2025: release < 461808 (4.7.2) → FAIL. 2019: Microsoft ayrı şart belirtmiyor → INFO | Microsoft |
| PC-006 | CPU hızı | < 1400 MHz → FAIL | Microsoft |
| PC-007 | CPU topolojisi | INFO (Faz 5 MAXDOP/tempdb için) | — |
| PC-008 | RAM | < 1024 MB → FAIL | Microsoft |
| PC-009 | Sistem sürücüsü boş alan | < 6 GB → FAIL (setup geçici dosyaları) | Microsoft |
| PC-019 | Binary sürücüsü (sistemden farklıysa) | Yok → FAIL, varsa INFO | — |
| PC-010/013/016 | D: / L: / T: mevcut ve yerel sabit disk | Yok veya DriveType≠3 → FAIL | Kurumsal standart |
| PC-011/014/017 | D: / L: / T: dosya sistemi | NTFS/ReFS değil → FAIL | Microsoft |
| PC-012/015/018 | D: / L: / T: allocation unit | 64 KB değil → WARN | Best practice |
| PC-030 | Bekleyen reboot | CBS, WU, PendingFileRename, ComputerRename, DomainJoin, UpdateExeVolatile → FAIL | SQL setup kuralı |
| PC-031 | Windows Installer servisi | Disabled → FAIL | SQL setup |
| PC-032 | Hedef instance durumu | Aynı ad + aynı major → WARN (idempotency). Aynı ad + farklı major → FAIL (ad çakışması, upgrade kapsam dışı) | İdempotency |
| PC-033 | Diğer SQL instance'lar | INFO | — |
| PC-034 | TCP port | Başka süreç veya farklı sürümdeki instance dinliyor → WARN; aynı sürümdeki hedef instance → INFO | Port çakışması |

## Faz 3 – Medya (`sql_media`)

ISO seçimi ortamın `sql_media_iso`'sundan, güncelleme `playbooks/group_vars/all/sql_update_catalog.yml`'den gelir.

| ID | Kontrol | FAIL/WARN koşulu | Neden önemli |
|---|---|---|---|
| MD-001 | Medya seçimi (controller) | Sürüm/CU geçersiz, CU başka sürüme ait, paylaşım/ISO tanımsız, kullanıcı adı-şifre eksik → job hedefe bağlanmadan durur | Yanlış CU en ucuz burada yakalanır |
| MD-002 | Medya paylaşımı erişimi (medya hesabıyla) | Erişilemiyor → FAIL (1219 çoklu bağlantı ayrıca açıklanır) | D-1: double-hop yerine açık salt-okuma hesap |
| MD-003 | Kaynak ISO paylaşımda | Yok → FAIL | |
| MD-004 | Kaynak güncelleme paketi paylaşımda | Yok → FAIL; RTM → SKIPPED | `<share>\Updates\<ver>\<file>` |
| MD-005 | Staging diski boş alan | Kopyalanacak boyut + pay (2 GB) yoksa → FAIL | Yarım kopya ile disk doldurmamak |
| MD-006 | ISO yerelde | Yoksa kopyalar (`.partial` → doğrulama → ad değişimi); aynı boyut + geçerli hash → `present` | İdempotency |
| MD-007 | ISO SHA256 | Uyuşmuyor → FAIL ve yerel kopya silinir; inventory'de hash yok → WARN (`sql_media_require_checksum: true` ile FAIL) | Bozuk/yanlış medya |
| MD-008 | Güncelleme paketi yerelde | MD-006 ile aynı mantık | |
| MD-009 | Paket imzası | Geçerli değil veya Microsoft Corporation değil → FAIL | Hash'e ek ikinci kontrol |
| MD-010 | Paket sürümü | Dosya/ürün sürümü katalogdaki build veya file_version değil → FAIL | Yanlış KB dosyası |
| MD-011 | Paket SHA256 | KB'deki hash ile uyuşmazlık → FAIL; katalogda hash yoksa WARN | Microsoft KB'de yayınlıyor |
| MD-012 | Artık mount | Önceki çalıştırmadan bağlı kalmışsa dismount → INFO | İptal edilen job temizliği |
| MD-013 | ISO mount + setup.exe | Mount olmuyor / setup.exe yok → FAIL | |
| MD-014 | setup.exe major sürümü | Seçilen sürümün major'ı değil (15/16/17) → FAIL | Yanlış ISO tanımı |
| MD-015 | Kontrol sonrası dismount | Dismount edilemedi → FAIL | ISO bağlı kalmamalı |

## Faz 4 – Kurulum (`sql_install`)

| ID | Kontrol | FAIL/WARN koşulu | Neden önemli |
|---|---|---|---|
| IN-001 | Kurulum seçimi (controller) | Sürüm geçersiz veya medya (Faz 3) hazır değil → FAIL | |
| IN-002 | Özellikler | Seçilen sürümün setup'ında olmayan özellik → çıkarılır, INFO | 2022+: BC/CONN/SDK/SNAC_SDK yok; 2025: DQC yok |
| IN-003 | Collation | Biçim hatalı veya sürüm listesinde yok → FAIL; liste yoksa WARN | Yanlış collation setup'ı yarıda keser, sonradan değiştirmek rebuild ister |
| IN-004 | sa şifre politikası | <12 karakter, 4 sınıftan <3, `"` içeriyor, login adını içeriyor → FAIL | Setup'ın politika hatasını kurulumdan önce yakalar |
| IN-005 | gMSA bu sunucuda kullanılabilir | `NetIsServiceAccount` false → FAIL | Sunucu gMSA şifre okuyucu grubunda değilse servis başlamaz |
| IN-006 | Sysadmin hesapları | DBA grubu / Ansible hesabı AD'de çözülemiyor → FAIL | |
| IN-007 | Instance durumu | Aynı sürüm kurulu → setup atlanır (INFO); farklı sürüm → FAIL | Idempotency; upgrade kapsam dışı |
| IN-008 | Sürücüler | D/L/T yok → FAIL | |
| IN-010 | Setup | exit 0 / 3010 değil → FAIL (Detail.txt yolu verilir) | |
| IN-011 | Setup sonucu | Summary.txt "Final result" Passed değil → FAIL | |
| IN-012 | Yeniden başlatma | Gerekli → INFO (izin varsa reboot) | |
| IN-100 | Instance'a bağlantı | Windows auth (Ansible hesabı) ile bağlanılamıyor → FAIL | |
| IN-101 | Ürün sürümü | Seçilen CU/RTM build değil → FAIL | Slipstream doğrulaması |
| IN-102 | Edition | Beklenen edition (lab: Developer) değil → FAIL | |
| IN-103 | Server collation | İstenen değil → FAIL | |
| IN-104 | Kimlik doğrulama | Mixed değil → FAIL | |
| IN-105 | sysadmin üyeleri | DBA grubu veya Ansible hesabı yok → FAIL | |
| IN-106/107/108 | Engine / Agent / SSIS servisi | gMSA, Automatic, Running değil → FAIL | |
| IN-109 | sa → maximus | Yeniden adlandırma (idempotent, SID 0x01) | Karar |
| IN-110 | Instant file initialization | Kapalı → WARN | Veri dosyası büyütme performansı |
| IN-111 | Varsayılan data/log/backup yolları | D/L/D standardı değil → FAIL | |
| IN-112 | Sistem DB / tempdb yerleşimi | Sistem DB D: dışında, tempdb T: dışında → FAIL | |
| IN-113 | Servis başlatma türü | `sql_install_delayed_start` (default: engine, agent, is) Automatic (Delayed Start) değil → ayarlanır; ayarlanamazsa FAIL | Lab: reboot sonrası gMSA'lı engine kendiliğinden başlamadı |
| IN-118 | Collation listesi | INFO; liste `files/collations/<ver>.txt` için dışa aktarılır | IN-003'ün kaynağı |
| IN-120 | Medya temizliği | Sadece başarılı kurulumda ve `sql_media_cleanup_after_install: true` (prod) | Karar |
