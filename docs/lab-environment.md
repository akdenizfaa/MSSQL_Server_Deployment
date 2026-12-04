# Lab ortamı (AKDENIZF – VMware Workstation Pro)

Geliştirmeleri hızlıca gerçek Windows + Kerberos üzerinde doğrulamak için. **Sadece lab.**
Üretim modeli (AAP, Machine credential, EE) için `docs/aap-setup.md`.

## Topoloji

```
AKDENIZF (Windows host, VMware Workstation Pro 25H2)
  │  VMnet8 (NAT) 192.168.100.0/24, gateway .2, host .1
  ├── LABDC01    192.168.100.10   WS2022 Std Eval Core, AD DS + DNS (lab.internal / LAB)
  ├── SQLTSTN01  192.168.100.21   WS2022 Std Eval, domain üyesi, WinRM HTTP 5985, RDP (NLA)
  │                               C: 30 GB (WinRE C: içinde), D: 10 GB data+system DB,
  │                               L: 4 GB log, T: 4 GB tempdb (NTFS 64K)
  └── ansible01  DHCP (NAT)       RHEL 10.2, ansible-core 2.16.16, pywinrm 0.5.0 + pykerberos
                                  ad çözümleme: /etc/hosts lab bloğu (sistem DNS'i değişmedi)
Medya: D:\VMWAREs\SQLSetup – SHA256SUMS.txt ile
        SQLServer2019-x64-ENU-Eval.iso, SQLServer2022-x64-ENU-Dev.iso, SQLServer2025-x64-ENU-EntDev.iso
        Updates\<2019|2022|2025>\  (CU paketleri)
        VM'lerden: \\192.168.100.1\SQLSetup$  (salt-okuma, AKDENIZF\svc_sqlmedia)
```

| Öğe | Değer |
|---|---|
| Domain / realm | `lab.internal` / `LAB.INTERNAL` |
| Ansible hesabı | `svc_ansible@LAB.INTERNAL` (OU=Lab), `SQL-Automation-Admins` grubu → SQL sunucularında yerel admin |
| SQL servis hesapları (gMSA) | `LAB\srv_TLabSQLGMSA$` (nonprod; okuyucu: `GT_SQLServers_T` ∋ SQLTSTN01) · `LAB\srv_PLabSQLGMSA$` (prod; okuyucu: `GT_SQLServers_P`) |
| DBA grubu | `LAB\GT_SQLTeam` (üye: Administrator) → kurulumlarda sysadmin |
| KDS root key | Lab'de 10 saat geriye tarihli (hemen kullanılabilsin diye). **Prod'da yapılmaz** |
| DNS forwarder | 192.168.100.2 (VMware NAT) |
| Saat kaynağı | LABDC01 → time.windows.com |
| Medya hesabı (D-1) | `AKDENIZF\svc_sqlmedia` – yerel, hiçbir gruba üye değil; sadece `SQLSetup$` paylaşımında Read |
| Medya paylaşımı | `\\192.168.100.1\SQLSetup$` → `D:\VMWAREs\SQLSetup`; firewall: 445/TCP yalnızca 192.168.100.0/24 |
| Script ISO | `D:\VMWAREs\lab\sqllab-scripts.iso` (etiket `SQLLAB`, içerik: `lab/windows/`) |

Şifreler hiçbir dosyada tutulmaz; her script ve test çalıştırması operatöre sorar.

## Kurulum sırası (yeniden kurmak gerekirse)

| # | Nerede | Komut |
|---|---|---|
| 1 | LABDC01 | `D:/Set-LabHost.ps1 -ComputerName LABDC01 -IPAddress 192.168.100.10 -DnsServer 192.168.100.2` |
| 2 | LABDC01 | `D:/Install-LabDC.ps1` (Administrator + DSRM şifresi) |
| 3 | LABDC01 | `D:/Initialize-LabDomain.ps1` (svc_ansible şifresi) |
| 4 | SQLTSTN01 | `$cd=(Get-Volume \| ? FileSystemLabel -eq SQLLAB).DriveLetter; & "${cd}:/Set-LabHost.ps1" -ComputerName SQLTSTN01 -IPAddress 192.168.100.21 -DnsServer 192.168.100.10 -JoinDomain lab.internal` |
| 5 | SQLTSTN01 | `& "${cd}:/Enable-LabManagement.ps1"` (LAB\Administrator ile) |
| 5b | LABDC01 (bir defalık) | `Invoke-Command -ComputerName labdc01.lab.internal -FilePath Initialize-LabSqlAccounts.ps1` (Domain Admin), sonra SQL host'ta `klist purge -li 0x3e7` |
| 6 | ansible01 | `git clone -b <branch> https://github.com/akdenizfaa/MSSQL_Server_Deployment.git ~/MSSQL_Server_Deployment && bash ~/MSSQL_Server_Deployment/lab/controller/setup-ansible01.sh` |

Medya paylaşımı (AKDENIZF, yönetici PowerShell): `D:\VMWAREs\lab\New-LabMediaShare.ps1`.
Hesap yoksa şifresini sorar (operatör yazar). Tekrar çalıştırılabilir; yeni ISO/CU ekledikten sonra
çalıştırmak SHA256SUMS.txt'yi yeniler. Mevcut `VMWAREs` paylaşımına (VM diskleri) hesaba yetki verilmez.

CU paketleri (AKDENIZF, yönetici gerekmez): `D:\VMWAREs\lab\Get-SqlServerUpdate.cmd`. Her sürümün katalogdaki
`latest` paketini Microsoft Update Catalog'dan (yoksa Download Center'dan) `Updates\<ver>\` altına indirir,
Microsoft imzasını ve sürümü kontrol eder ve SHA256SUMS.txt'yi günceller. Belirli bir CU: `Get-SqlServerUpdate.cmd -Update 2022-CU27`.

**Edition:** lab kurulumları **Developer** edition ile yapılır (karar 2026-12-03, Faz 4).

## Test çalıştırma (ansible01)

```bash
cd ~/MSSQL_Server_Deployment
lab/controller/run.sh 00                       # bağlantı
lab/controller/run.sh 01 -e sql_version=2025   # precheck
lab/controller/run.sh 02 -e sql_version=2025 -e sql_update=RTM   # medya (svc_sqlmedia şifresini de sorar)
```
`run.sh` önce `git pull` yapar, svc_ansible şifresini `--ask-pass` ile sorar, çıktıyı `lab/logs/` altına da yazar.

## Bilinen tuzaklar

| Durum | Çözüm |
|---|---|
| VMware Easy Install + Evaluation ISO: "Windows cannot find the Microsoft Software License Terms" | Easy Install'ın `autoinst.flp` disketini kaldırıp kurulumu sihirbazdan elle yapın |
| VMware Tools ISO, script ISO'nun yerine CD'ye takılır | Tools'u kurun, sonra VM → Settings → CD/DVD ile `sqllab-scripts.iso`'yu tekrar takın |
| Linux konsola yapıştırınca karakterler bozuluyor (host TR klavye) | Yapıştırmadan önce `loadkeys us`; elle yazmaya dönünce `loadkeys trq` |
| ansible01 klon: `Consumer profile ... has been deleted from the server` | `subscription-manager clean && subscription-manager register` |
| Red Hat hesabında abonelik yok: "no repositories available through subscriptions" | `lab/controller/enable-ubi-repos.sh` (herkese açık UBI 10 depoları; gerekli 4 paket mevcut) |
| `pywinrm[kerberos]` kurulumu gcc hatası | pykerberos'un Linux wheel'i yok: gcc, krb5-devel, python3-devel gerekli (setup script kurar) |
| Claude'un ekran kontrolü VM konsoluna tuş gönderemiyor | RDP ile bağlanılır (SQLTSTN01); RDP yoksa operatör yazar |
| Disk büyütme: VMware snapshot'lı diski büyütmez | Önce snapshot silinir, sonra Expand, sonra yeni snapshot |
| C: büyümüyor (arkasında Recovery bölümü) | `reagentc /disable` → Recovery bölümünü sil → C: genişlet → `reagentc /enable` |
| Medya paylaşımına AKDENIZF adıyla erişilemiyor | AKDENIZF lab DNS'inde yok; `\\192.168.100.1\SQLSetup$` kullanılır (NTLM, yerel hesap) |
| SQL 2022 Evaluation Center indiricisi: "This version of the installer is no longer supported" | Developer SSEI (`download.microsoft.com`, aka.ms/sqlserver2022developer) |

## Snapshot'lar (dönüş noktaları)

| VM | Snapshot | Alındığı an | Durum |
|---|---|---|---|
| SQLTSTN01 | **`lab-ready`** | 2026-12-03 10:56, kapalı | Domain üyesi (`lab.internal`), **SQL kurulu değil**, WinRM 5985 + RDP (NLA) açık, diskler C 30 / D 10 / L 4 / T 4 GB, WinRE C: içinde |
| LABDC01 | **`dc-ready`** (⚠️ gMSA/GT_SQLTeam öncesi; dönülürse `Initialize-LabSqlAccounts.ps1` tekrar çalıştırılır) | 2026-12-03 10:56, kapalı | AD DS + DNS (`lab.internal`), `svc_ansible`, `SQL-Automation-Admins`, DNS forwarder, saat kaynağı |

Geri dönüş sırası: **önce LABDC01 → `dc-ready`, sonra SQLTSTN01 → `lab-ready`**.
İki snapshot da VM **kapalıyken** alındı: dönüşten sonra VM'i **Power On** yapın (yoksa job CN-003 "WinRM port reachable: none" ile durur).
LABDC01'i `dc-ready`'ye döndürmek Faz 4 gMSA/grup nesnelerini siler; Faz 4 testleri için sadece SQLTSTN01 döndürülür.
Tek DC olduğu için DC snapshot'ına dönmek USN rollback riski taşımaz; ikinci bir DC eklenirse bu yöntem kullanılmamalı.
Kurulum testlerinde (Faz 4) her denemeden sonra SQLTSTN01 `lab-ready`'ye döndürülür.

Silinen: SQLTSTN01 `Snapshot 1pre-lab-baseline` (workgroup hali; disk büyütme için kullanıcı onayıyla silindi).

## Uzaktan yönetim notu

VMware konsoluna Claude tuş gönderemiyor; SQLTSTN01'de RDP açıldıktan sonra komutlar
Uzak Masaüstü (`192.168.100.21`) üzerinden çalıştırılabiliyor (oturum açma şifresini operatör girer).
LABDC01'e RDP açık değil; gerekirse SQLTSTN01'den `Invoke-Command -ComputerName labdc01.lab.internal` ile yönetilir.
