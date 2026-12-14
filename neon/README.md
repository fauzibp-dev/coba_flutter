# Flutter KKMP Kerten di Neon

Versi `1.5.5+9` memakai gateway pada branch Neon `flutter-neon-integration`. Branch itu berasal dari salinan migrasi 14 Desember 2026. Gunakan build ini untuk memvalidasi data sebelum menentukan waktu peralihan aplikasi produksi.

## Menjalankan dari VS Code

Dari repo Flutter, checkout `codex/neon-flutter`, jalankan `flutter pub get`, pilih perangkat Android, lalu jalankan aplikasi. Endpoint uji sudah menjadi nilai bawaan pada branch ini.

```sh
git fetch origin codex/neon-flutter
git switch --track origin/codex/neon-flutter
flutter pub get
flutter run
```

Bila branch lokal sudah ada, jalankan `git switch codex/neon-flutter` lalu `git pull --ff-only`. Gunakan `--dart-define=KKMP_API_URL=https://alamat-gateway` untuk build yang memakai deployment gateway lain.

## Koneksi dan login

- Flutter mempertahankan alur masuk, daftar, keluar, pemulihan kata sandi, dan pengaturan akun dari Supabase Auth. Gateway memverifikasi issuer, audience, tanda tangan, masa berlaku, dan role token sebelum memakai identitasnya untuk kueri ke Neon.
- Konfirmasi pendaftaran, perubahan email, dan pemulihan kata sandi pada Android dan iOS memakai `com.fauzibondanp.shopmart://auth-callback`. Daftarkan URL persis itu pada **Authentication → URL Configuration → Redirect URLs** di project Supabase yang dipakai. Buka tautan email pada perangkat yang memulai proses agar Supabase dapat menukar kode PKCE.
- Untuk mengirim email konfirmasi dan pemulihan kepada pelanggan, konfigurasi SMTP di Supabase. Pengirim bawaan Supabase terbatas pada anggota tim proyek.
- Gateway menerbitkan token internal untuk Data API. UUID akun dari token yang telah diverifikasi dipakai untuk menyinkronkan identitas dan profil. Kebijakan PostgreSQL mengatur data pelanggan, admin toko, dan Super Admin.
- Semua permintaan data PostgREST dari Flutter memakai gateway. Katalog terbuka untuk pengunjung. Keranjang, checkout, pesanan, dan operasi pengelola memerlukan sesi yang sah.
- Chat memuat pesan dari Neon setiap empat detik selama percakapan terbuka. Foto produk yang sudah disalin membaca Neon Object Storage. Upload baru juga memakai Neon. Bukti bayar dan lampiran lama disalin ketika pertama kali dapat dibaca dengan sesi yang berizin. Foto ulasan disimpan privat dan diberikan URL sementara setelah ulasannya tampil.
- Pemicu terjadwal Neon menjalankan fungsi kedaluwarsa pesanan dengan role khusus. Kunci penandatanganan Data API dan kredensial penyimpanan tersedia di lingkungan server.

## Menyiapkan cabang tambahan

1. Buat branch Neon dari snapshot aplikasi yang sudah diverifikasi. Jalankan `001_flutter_gateway.sql` melalui koneksi pemilik database.
2. Deploy Function `kkmpgateway` dari `backend/dist/index.mjs`. Jalankan `npm ci`, `npm test`, dan `npm run build` dari `backend/` untuk menyiapkan bundel.
3. Isi `KKMP_SUPABASE_AUTH_URL`, `KKMP_SUPABASE_PUBLIC_KEY`, dan `KKMP_DATA_SIGNING_JWK` melalui konfigurasi deployment. Gunakan JWK privat ES256 dengan `kid`. Endpoint `/.well-known/jwks.json` menerbitkan kunci publiknya. Untuk dashboard web yang terpisah origin, daftarkan origin yang dipakai pada `KKMP_WEB_ORIGINS`.
4. Pada salinan yang sudah memiliki role `authenticated`, ubah nama role tersebut ke `kkmp_authenticated_permissions` sebelum provisioning Neon Data API. Aktifkan provider eksternal menggunakan JWKS gateway, audience `kkmp-kerten-data`, schema `public`, dan kebijakan anonim `anon`. Pertahankan schema Auth dari salinan dan grant tabel yang sudah diaudit. Jalankan `002_gateway_roles.sql` setelah role Data API tersedia.
5. Buat bucket publik `product-images` dan bucket privat `payment-proofs`, `chat-attachments`, `return-evidence`, serta `review-images`. Pakai kredensial storage yang disediakan runtime Neon. Gateway akan membaca `NEON_DATA_API_URL` yang diinjeksi Neon atau override `KKMP_DATA_API_URL`.
6. Buat trigger `kkmp-expire-orders` yang memanggil `POST /jobs/expire-orders` setiap 10 menit. Verifikasi `/kkmp/health`, akses pengunjung, serta alur login dan pesanan di perangkat yang akan dipakai.

## Uji sebelum peralihan produksi

Uji login dengan akun yang bisa dipakai, pastikan riwayat pesanan mengikuti akun tersebut, lalu coba alamat, jumlah barang, checkout, chat, dan unggahan sebagai pelanggan. Uji pemulihan kata sandi sampai berhasil masuk dengan kata sandi baru. Uji pengelolaan produk dan bukti bayar dengan peran pengelola yang sesuai. Cek juga satu sesi pengunjung untuk memastikan katalog tampil.

Pilih satu waktu peralihan transaksi setelah backend dan APK yang kompatibel siap. Salin perubahan yang masuk sejak snapshot uji, cocokkan stok dan pesanan, lalu arahkan build produksi ke gateway produksi.
