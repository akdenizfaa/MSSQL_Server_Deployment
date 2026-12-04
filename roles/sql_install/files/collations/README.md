# Geçerli collation listeleri

`<sürüm>.txt` (2019.txt, 2022.txt, 2025.txt): o sürümün `sys.fn_helpcollations()` çıktısı, satır başına bir ad.

- Dosya varsa: survey'de girilen collation kurulumdan ÖNCE bu listeye karşı doğrulanır (IN-003 FAIL).
- Dosya yoksa: sadece biçim kontrol edilir (IN-003 WARN).

Liste ilk kurulumdan sonra otomatik üretilir: 03_install job'u sonunda `sql_install_collations`
artifact'ı olarak döner (IN-118). Lab'de `lab/controller/run.sh 03` bunu `lab/logs/collations-<ver>.txt`
dosyasına yazar; dosya buraya kopyalanıp commit edilir.

Mevcut listeler (lab, 2026-12-04/05): 2019 = 5508, 2022 = 5508 (2019 ile aynı), 2025 = 5540 (+32 `Chinese_*_160_*_UTF8`).
