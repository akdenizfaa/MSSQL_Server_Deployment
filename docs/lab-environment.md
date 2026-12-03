# Lab ortamı (AKDENIZF – VMware Workstation Pro)

Geliştirmeleri hızlıca gerçek Windows + Kerberos üzerinde doğrulamak için. **Sadece lab.**
Üretim modeli (AAP, Machine credential, EE) için `docs/aap-setup.md`.

## Topoloji

```
AKDENIZF (Windows host, VMware Workstation Pro 25H2)
  │  VMnet8 (NAT) 192.168.100.0/24, gateway .2, host .1
  ├── LABDC01    192.168.100.10   WS2022 Std Eval Core, AD DS + DNS (lab.internal / LAB)
  ├── SQLTSTN01  192.168.100.21   WS2022 Std Eval, domain üyesi, WinRM HTTP 5985
  │                               D: data+system DB, L: log, T: tempdb (3 GB, NTFS 64K)
  └── ansible01  DHCP (NAT)       RHEL 10.2, ansible-core 2.16.16, pywinrm 0.5.0 + pykerberos
                                  ad çözümleme: /etc/hosts lab bloğu (sistem DNS'i değişmedi)
Medya: \\AKDENIZF\VMWAREs\SQLSetup  (D:\VMWAREs\SQLSetup) – şu an sadece SQL Server 2025 EntDev ISO
```

| Öğe | Değer |
|---|---|
| Domain / realm | `lab.internal` / `LAB.INTERNAL` |
| Ansible hesabı | `svc_ansible@LAB.INTERNAL` (OU=Lab), `SQL-Automation-Admins` grubu → SQL sunucularında yerel admin |
| DNS forwarder | 192.168.100.2 (VMware NAT) |
| Saat kaynağı | LABDC01 → time.windows.com |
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
| 6 | ansible01 | `git clone -b <branch> https://github.com/akdenizfaa/MSSQL_Server_Deployment.git ~/MSSQL_Server_Deployment && bash ~/MSSQL_Server_Deployment/lab/controller/setup-ansible01.sh` |

## Test çalıştırma (ansible01)

```bash
cd ~/MSSQL_Server_Deployment
lab/controller/run.sh 00                       # bağlantı
lab/controller/run.sh 01 -e sql_version=2025   # precheck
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
| Claude'un ekran kontrolü VM konsoluna tuş gönderemiyor | VM içi komutları operatör yazar; Claude ekrandan doğrular |

## Snapshot önerisi

Faz 4 (kurulum) testlerinde hızlı geri dönüş için, VM'ler kapalıyken:
- SQLTSTN01 → `lab-ready` (domain'e katılmış, SQL kurulmamış)
- LABDC01 → `dc-ready`

Mevcut: SQLTSTN01 → `Snapshot 1pre-lab-baseline` (workgroup, Bridged; ad yazım hatası ile alındı).
