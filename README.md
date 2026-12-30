# ScreenInset

ScreenInset adalah utilitas tampilan macOS berbasis Rust untuk membuat layar virtual dengan resolusi HiDPI kustom dan margin desktop yang dapat diatur. Layar virtual menjadi layar utama, lalu seluruh desktop, termasuk menu bar, Dock, dan jendela, ditampilkan di area yang dipilih pada layar bawaan.

## Unduh dan instal

**[Unduh ScreenInset v0.1.0 untuk Mac Apple Silicon (ZIP)](https://github.com/muzakkiMaulana/screen-inset/releases/download/v0.1.0/ScreenInset-v0.1.0-macos-arm64.zip)**

1. Ekstrak ZIP, lalu pindahkan `ScreenInset.app` ke folder **Applications**.
2. Buka ScreenInset dan beri izin **Screen & System Audio Recording** saat diminta. Buka ulang app jika macOS memintanya.
3. Atur margin kiri, lalu klik **Aktifkan**. Klik **Stop** untuk kembali ke tampilan bawaan.

Build ini memakai tanda tangan ad hoc. Jika macOS memblokir pembukaan pertama, lihat [panduan Apple](https://support.apple.com/en-sg/guide/mac-help/mchleab3a043/mac).

## Fitur dan pratinjau

- **Seluruh desktop di area pilihan.** Layar virtual menjadi layar utama, lalu menu bar, Dock, dan jendela ditampilkan di sebelah kanan margin.
- **Margin kiri yang bisa diatur.** Masukkan ukuran dalam poin atau perkiraan sentimeter dan lihat pratinjaunya sebelum mengaktifkan.
- **Resolusi otomatis atau kustom.** Pakai tinggi penuh panel atau tentukan lebar dan tinggi sendiri. Kedua mode mendukung HiDPI.
- **Kontrol dari menu bar.** Hentikan sesi untuk kembali ke tampilan bawaan. ScreenInset mencoba memulihkan sesi aktif setelah Mac bangun atau dibuka kuncinya.

<img src="docs/screen-inset-settings.png" width="540" alt="Jendela ScreenInset dengan pengaturan margin kiri, resolusi HiDPI, dan pratinjau area desktop di sebelah kanan margin.">

*Di pratinjau, bidang biru menunjukkan area desktop dan strip hitam menunjukkan margin kiri.*

## Build lokal

Butuh macOS, Rust 1.82 atau lebih baru, dan Xcode Command Line Tools dengan SDK yang menyediakan ScreenCaptureKit. Cargo tidak mengunduh dependensi proyek ini. App dibangun untuk arsitektur Mac yang menjalankan perintah.

```sh
git clone https://github.com/muzakkiMaulana/screen-inset.git
cd screen-inset
cargo test --locked
sh scripts/build-app.sh
open 'dist/ScreenInset.app'
```

## Pakai

1. Masukkan **margin kiri** dalam poin macOS. Pilihan cm memperkirakan jarak dari ukuran fisik yang dilaporkan panel. Sesuaikan margin dari hasil yang terlihat di panel.
2. Biarkan **Resolusi kustom** kosong untuk memakai area setinggi penuh. Centang pilihan itu dan isi lebar serta tinggi untuk mengatur sendiri ukuran desktop. **HiDPI** meminta 2× piksel per poin. Mode kustom dengan rasio berbeda tetap menampilkan seluruh desktop, dengan ruang kosong bila diperlukan.
3. Klik **Aktifkan**. macOS mungkin meminta izin **Screen & System Audio Recording**. Berikan izin untuk ScreenInset dan buka ulang app bila diminta. App memproses gambar secara lokal dan tidak mengaktifkan tangkapan audio.
4. Klik **Stop** di app atau menu bar, atau tekan **⌃⌥⌘K** untuk kembali. Jika mode aktif sebelum sleep atau lock, app akan mencoba memulihkannya setelah buka kunci. Kalau gagal, desktop bawaan tersedia kembali.

Contoh untuk panel **1440 × 900 poin**. Margin **136 poin** memberikan desktop **1304 × 900 HiDPI** dengan tangkapan **2608 × 1800 piksel**. Margin fisiknya sekitar **2,7 cm** pada panel dengan lebar 28,65 cm.

## Diagnosis dan kompatibilitas

```sh
'dist/ScreenInset.app/Contents/MacOS/screen-inset' --diagnose
'dist/ScreenInset.app/Contents/MacOS/screen-inset' --probe-display 1304 900
```

Diagnosis menampilkan ukuran, skala, dan perkiraan ukuran fisik panel. Probe membuat dan melepas layar virtual sementara, menampilkan apakah mode cocok dan memeriksa layar utama kembali ke keadaan sebelumnya. Probe tidak memerlukan izin tangkap layar.

Versi awal menargetkan panel bawaan MacBook. Pembuatan layar virtual memakai `CGVirtualDisplay`, antarmuka macOS yang tidak didokumentasikan untuk aplikasi umum. Kompatibilitas dapat berubah setelah pembaruan macOS. ScreenCaptureKit, CoreGraphics, AppKit, dan Metal menangani tangkapan, penataan layar, dan presentasi. Rust menangani geometri dan transisi sesi. Kode di `native/` menjembatani kerangka kerja Apple dengan Rust.

| Perangkat | Versi macOS | Status |
|---|---|---|
| MacBook dengan Apple M1 | 27.3.1 (26C91) | Mode 1304 × 900 dan 1280 × 800 HiDPI, layar utama, overlay panel, Stop, dan pemulihan setelah layar menyala lagi terverifikasi |
| Mac Apple Silicon lain dan Mac Intel | Beragam | Belum diuji |

Pada pengujian panel 1440 × 900 poin, target margin 136 poin terlihat sekitar 135 poin pada screenshot panel yang ditampilkan di Preview. Delapan tes Cargo memeriksa geometri dan transisi sesi. Pintasan darurat global perlu diuji dengan keyboard fisik sebelum mengandalkannya.

Untuk melaporkan masalah, cantumkan versi macOS, model Mac, hasil `--diagnose`, ukuran yang dipilih, dan langkah sebelum masalah muncul.

## Distribusi

Kode dan build lokal menggunakan lisensi MIT. Skrip memberi tanda tangan lokal pada bundle. Penerbit paket siap unduh dapat memasang Developer ID lewat `SCREEN_INSET_SIGN_IDENTITY` dan menjalankan proses notarisasi Apple secara terpisah.
