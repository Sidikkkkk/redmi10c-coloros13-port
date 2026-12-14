# Redmi 10C (`fog`) ← OnePlus 8T ColorOS 13 / OxygenOS 13 Port Pipeline

Pipeline otomatis berbasis **GitHub Actions** untuk mem-port **ColorOS 13.1 / OxygenOS 13.1 (Android 13)** dari **OnePlus 8T (`KB2000`/`KB2001`/`KB2003`/`KB2005`)** ke **Xiaomi Redmi 10C (`fog` / `rain` / `wind` — Snapdragon 680 `SM6225`)**.

---

## Ringkasan Arsitektur Porting

| Komponen | Base (Redmi 10C `fog`) | Donor (OnePlus 8T `kebab`) | Penanganan di Pipeline |
| :--- | :--- | :--- | :--- |
| **SoC & Kernel** | Snapdragon 680 (`SM6225`), Kernel `4.19` | Snapdragon 865 (`SM8250`) | **100% mempertahankan `boot`, `vendor_boot`, `dtbo`, `vendor`, & firmware Redmi 10C** |
| **Partisi & FS** | Virtual A/B, `super` **8.5 GiB**, **EXT4** | Virtual A/B, EROFS + `my_*` | Partisi `my_*` digabung ke `/system/my_*` + symlink `/mnt/vendor/my_*`, dikemas ulang ke **EXT4** agar terbaca kernel 4.19 `fog` |
| **Layar** | 6.71" `720×1650` **60Hz IPS LCD** (`320 dpi`) | 6.55" `1080×2400` 120Hz AMOLED | Hapus override resolusi/zoom/punch-hole/120Hz/HDR/AOD 8T, kunci `ro.sf.lcd_density=320` |
| **Sidik Jari** | **Rear Capacitive** (Belakang) | Optical Under-Display (UDFPS) | Hapus flag fitur `fingerprint.optical` / `udfps` di XML OPlus, pertahankan HAL FP `vendor` Redmi 10C |
| **Haptics & Slider** | ERM Vibrator biasa, tanpa Alert Slider | Linear Motor (Richtap) + Alert Slider | Hapus permission `lmvibrator`, `richtap`, `tri_state_key`, `alert_slider` |
| **Audio & Baterai** | `audio_policy` SM6225, `5000 mAh` | SM8250, `4500 mAh` | Pertahankan `audio_policy_configuration.xml` Redmi 10C, patch `power_profile.xml` → `5000 mAh` |
| **AVB / Keamanan** | AVB 2.0 + `vbmeta` | — | Disable verity & verification di `vbmeta*.img` (offset `123 = 0x03`) + bersihkan flag `avb` di `fstab` |
| **Anti-Brick OTA** | — | OPlus OTA Updater (`KB200x`) | Hapus `OplusOTA` / `SAU` agar sistem tidak pernah mengunduh & flash OTA OnePlus 8T |

---

## Pilihan Base ROM & Donor OTA OnePlus 8T

### 1. Base ROM Redmi 10C (Sudah Terverifikasi Otomatis)
- **`global_V14.0.9.0.TGEMIXM`** *(Rekomendasi — terbaru, 2025-03-04, Android 13 MIUI 14 Global)*
- **`indonesia_V14.0.6.0.TGEIDXM`** *(Android 13 MIUI 14 Indonesia)*
- **`india_V14.0.7.0.TGEINXM`** *(Android 13 MIUI 14 India)*

### 2. Donor OTA OnePlus 8T (`kebab`)
- **`KB2000_CN_ColorOS13`** → **ColorOS 13.1 China** (tampilan penuh ColorOS, fitur kustomisasi paling banyak, butuh GApps manual jika ingin Play Store).
- **`KB2005_GLO_OxygenOS13`** → **OxygenOS 13.1 Global** (basis kode OPlus/ColorOS 13.1 yang sama, **sudah ada Bahasa Indonesia & Google Play bawaan**).
- **`KB2003_EU_OxygenOS13`** / **`KB2001_IN_OxygenOS13`** → OxygenOS 13.1 Eropa / India.
- **`custom_url`** → Jika server OTA resmi OnePlus memblokir query Android 13 atau mendorong Android 14 (`H`), Anda bisa menempelkan **link direct Full OTA `.zip` OnePlus 8T (Android 13 / `F.xx`)** di kolom `port_rom_custom_url` (bisa didapat dari aplikasi **Oxygen Updater** di Play Store dengan memilih perangkat *OnePlus 8T*, metode *Full Update*, atau dari thread archive XDA OnePlus 8T).

---

## Cara Menjalankan Build di GitHub Actions

1. **Buat repository baru di GitHub** (misalnya `redmi10c-coloros13-port`, boleh *Public* atau *Private*).
2. **Push folder proyek ini ke GitHub**:
   ```bash
   git init
   git add .
   git commit -m "Initial Redmi 10C (fog) <- OnePlus 8T ColorOS 13 port pipeline"
   git branch -M main
   git remote add origin https://github.com/<USERNAME>/redmi10c-coloros13-port.git
   git push -u origin main
   ```
3. Buka repo di browser → tab **Actions** → pilih workflow **`Port OnePlus 8T ColorOS 13 to Redmi 10C (fog)`** → klik **Run workflow**.
4. Pengaturan yang disarankan untuk **percobaan pertama (First Bring-Up)**:
   - `base_rom_preset`: `global_V14.0.9.0.TGEMIXM` (atau `indonesia_V14.0.6.0.TGEIDXM`)
   - `oneplus8t_preset`: `KB2000_CN_ColorOS13` *(atau `KB2005_GLO_OxygenOS13` untuk versi Global/GMS)*
   - `output_format`: `recovery_zip` *(atau `fastboot_zip` jika ingin flash lewat PC)*
   - `debloat_level`: `safe` *(otomatis naik ke `aggressive` jika ukuran EXT4 mendekati batas 8.5 GiB)*
   - `selinux_permissive`: `true`
   - `enable_early_adb`: `true`
5. Tunggu build selesai (~15–25 menit). Unduh hasil ROM di bagian **Artifacts** di halaman workflow run (gratis hingga 10 GB per file).
   - Jika Anda mengaktifkan `publish_github_release: true` dan file > 1.8 GiB, skrip otomatis memecahnya menjadi `.part000`, `.part001`, dst. Gabungkan lagi sebelum flash:
     - **Windows (CMD)**: `copy /b *.zip.part* ROM_FINAL.zip`
     - **Linux / Android**: `cat *.zip.part* > ROM_FINAL.zip`

---

## Cara Flashing ke Redmi 10C (`fog`)

> **PERINGATAN:** Selalu backup data penting dan partisi **`efs` / `modemst1` / `modemst2` / `persist`** di Custom Recovery sebelum mencoba port ROM pertama kali.

### Opsi A — Lewat Custom Recovery (OrangeFox / TWRP)
1. Masuk ke **OrangeFox / TWRP**.
2. Pastikan **Active Slot = A** (*Reboot → Slot A*).
3. Install file `*_RECOVERY.zip` (skrip `update-binary` otomatis flash `vbmeta*`, `boot`, `vendor_boot`, `dtbo` ke slot A & B lalu menyusun ulang `super` dari chunk raw 1.5 GiB).
4. **WAJIB Format Data** (*Wipe → Format Data → ketik `yes`*).
5. Reboot System (boot pertama biasanya **3–6 menit**).

### Opsi B — Lewat Fastboot di PC
1. Ekstrak file `*_FASTBOOT.zip` di PC.
2. Masuk ke **Fastboot Mode** di Redmi 10C (`Volume Bawah + Power`) lalu sambungkan ke PC.
3. Jalankan:
   - **Windows**: klik dua kali `flash_fastboot.bat` → pilih `y` saat ditanya *Format Data*.
   - **Linux / macOS**: `bash flash_fastboot.sh --wipe`

---

## Debugging Jika Bootloop / Ada Bug Hardware (Iterasi Bring-Up)

Karena ini port **lintas chipset (`SM8250` → `SM6225`) dan lintas vendor (`OnePlus/OPlus` → `Xiaomi`)**, hampir pasti butuh **1–3 kali iterasi logcat** untuk mencapai boot sempurna dan memperbaiki hardware (kamera/sidik jari/audio/sensor).

1. **Saat macet di bootanimation (dengan `enable_early_adb: true`)**:
   Sambungkan HP ke PC lalu jalankan:
   ```bash
   adb logcat -b all > bootlog.txt
   ```
   Tunggu 20–30 detik lalu tekan `Ctrl+C`, dan periksa error `FATAL EXCEPTION`, `waitForService`, `UnsatisfiedLinkError`, atau `avc: denied`.
2. **Saat macet di logo Redmi / restart ke Recovery (sebelum `adbd` naik)**:
   Masuk ke OrangeFox/TWRP → Terminal / ADB PC, lalu tarik kernel panic / last log:
   ```bash
   adb pull /sys/fs/pstore/ boot_pstore/
   adb shell dmesg > recovery_dmesg.txt
   ```
3. Kirimkan potongan error dari `bootlog.txt` atau `boot_pstore/` agar kita bisa langsung menambahkan patch yang tepat (misalnya shim HAL, patch `services.jar`, atau fix SELinux/overlay) lalu build ulang lewat GitHub Actions!
