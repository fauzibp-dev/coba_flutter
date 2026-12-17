# KKMP Kerten Web — private preview

## Belanja web

Pelanggan membuka [Belanja KKMP Kerten](https://kkmp-web.vercel.app/marketplace), memilih produk, lalu masuk dengan akun koperasi ketika checkout. Keranjang perangkat yang belum masuk digabung setelah autentikasi. Keranjang akun, pesanan, dan stok memakai Supabase yang sama dengan aplikasi Android. Pembeli melihat total dari basis data sebelum mengirim pesanan dan dapat memantau proses di Pesanan Saya.

Bayar saat mengambil barang tersedia melalui metode COD. Pengelola dapat menyimpan rekening penerimaan dan area pengantaran dari **Admin → Toko**. Checkout web menawarkan transfer dan pengantaran sesuai data yang aktif. Pendaftaran menggunakan verifikasi email Supabase Auth.

Rilis checkout memakai migrasi `supabase/migrations/20261217184752_shared_web_storefront_checkout.sql`. Aktifkan `KKMP_WEB_CHECKOUT_ENABLED=true` di Vercel Production setelah migrasi. Jalankan `npm test` dan `npm run build` dari `web`. `web/scripts/verify-storefront.sql` memeriksa kontrak keranjang bersama, COD, perhitungan ongkir, transfer, akses, dan pembatalan pada basis data terisolasi, lalu membatalkan semua data pengujian.

## Admin operasional

Buka [Admin KKMP Kerten](https://kkmp-web.vercel.app/admin) dan masuk menggunakan akun koperasi. Supabase memeriksa keanggotaan toko atau peran Super Admin. Pesanan dan stok menggunakan basis data Supabase yang sama dengan Android. Pelanggan berbelanja melalui website dan Android dengan akun yang sama.

Rilis ini memakai migrasi `supabase/migrations/20261217181318_operational_web_admin.sql`. Aktifkan `KKMP_OPERATIONAL_ADMIN_ENABLED=true` pada deployment Production bersama `KKMP_PUBLIC_CATALOG_ONLY=true`, `KKMP_PUBLIC_CATALOG_KEY` dan `KKMP_AUTH_URL` dari proyek Supabase koperasi. Deployment Preview memakai gateway dan akun pengujian yang dikonfigurasi sebelumnya.

Jalankan `npm test` dan `npm run build` dari direktori `web`. Skrip `web/scripts/verify-operational-admin.sql` memeriksa POS, hak akses, checkout Android, pembayaran, retur, pengadaan, opname, serta publikasi pada salinan basis data dan membatalkan semua perubahan data pengujian.

## Integrasi pengujian

Judul magang: **PERANCANGAN DAN IMPLEMENTASI ARSITEKTUR PLATFORM KOPERASI DIGITAL BERBASIS ANDROID DAN WEB DENGAN INTEGRASI COMMERCE, BACK-OFFICE OPERATIONS, DAN PENGENDALIAN AKSES BERBASIS PERAN PADA KKMP KERTEN**

## Arsitektur
Next.js App Router sebagai BFF (Backend for Frontend). Browser -> Next server actions -> Supabase Auth (akun lama) -> gateway Neon -> Data API -> PostgreSQL RLS/RPC. Tidak ada service role atau koneksi owner database pada web. Tidak ada database transaksi duplikat. Sesi server memakai cookie HttpOnly, SameSite=Lax, Secure pada production dan maksimal satu jam; login ulang ketika habis, refresh token belum diimplementasikan. Semua halaman dan aksi memeriksa allowlist UUID pengguna melalui endpoint Auth. Pendaftaran publik tidak tersedia.

## Menjalankan
- Node 22+, buka folder web.
- Salin .env.example ke .env.local. Isi KKMP_AUTH_KEY dari publishable key proyek Supabase, KKMP_ALLOWED_USER_IDS dengan UUID Auth akun penguji milik Anda (Authentication > Users), jangan menggunakan service-role. Gateway default staging.
- npm install; npm test; npm run dev. Buka http://localhost:3000.
- npm run build; npm start untuk memeriksa build.

## Deployment Vercel
Import repo fauzibp-dev/coba_flutter; gunakan codex/kkmp-web sebagai branch preview, Root Directory web, Next.js, Node 22. Atur tiga endpoint/key dan allowlist pada Environment Variables. Aktifkan Deployment Protection jika tersedia. Jangan arahkan ke production Neon kosong. Jangan buka registrasi atau akses publik sampai UAT dan SMTP selesai. Tidak perlu domain sendiri. Web dan APK staging harus menggunakan gateway staging yang sama. Vercel preview tidak berarti cutover produksi.

## Cakupan implementasi pertama
- Landing page dengan CMS enam field teks menggunakan app_settings key kkmp_web_landing_v1, is_public=false selama internal. Migrasi neon/migrations/003_web_landing_read.sql memberi SELECT hanya untuk key CMS kepada authenticated; RLS asli membatasi penulisan Super Admin. Terapkan pada branch staging/tujuan yang sesuai sebelum UAT CMS. Konten CMS bukan penyimpanan rahasia. Belum ada workflow draft/publish, histori revisi atau unggah CMS.
- Marketplace: pencarian/filter atas 100 produk terbaru, gambar, varian, cart bersama, tambah alamat, quote dan checkout RPC yang sama dengan Android (UUID retry; create_checkout_v2 memeriksa ID sebelum quote ulang), riwayat pesanan.
- Admin: daftar dan status pesanan; daftar produk/inventaris dan tambah produk oleh Super Admin; metadata pembayaran (verifikasi file asli masih melalui Android); monitoring pemasok, PO, stocktake; Super Admin daftar pengguna/peran, perubahan keanggotaan dan hak Super Admin (akun sendiri diblokir), audit, CMS. Edit produk, pengadaan mutasi, stock opname mutasi, bukti bayar upload/view, retur, chat, reset/email callback dan refresh sesi belum selesai.
- Customer, owner/admin/staff store dan Super Admin mengikuti database, bukan role buatan web. Tidak mengubah DB atau gateway. UI bukan pengganti RLS. Batas 100 baris untuk preview; pagination/reporting lengkap belum ada.

## Acceptance test (belum E2E)
1. Tanpa cookie atau UUID di luar allowlist: hanya login, akses /admin dan action ditolak.
2. Login dengan akun lama; cocokkan UUID dan riwayat pesanan dengan Android. Akun customer non-staff tidak boleh mengakses admin atau CMS; staff toko A tidak boleh melihat data privat toko B; Super Admin dapat melihat lintas toko.
3. Edit judul CMS, simpan, reload landing; pastikan customer tidak bisa mengubah app_settings.
4. Tambah item dari Android lalu baca web; ubah jumlah dari web lalu baca Android. Tambah alamat (UAT-036); reload, pilih saat checkout. Quote dengan alamat/voucher valid dan invalid.
5. Checkout hanya data uji; retry UUID yang sama harus menghasilkan satu order; periksa stok, pembayaran, audit, dan riwayat Android. Jangan kirim uang sungguhan. Uji race stok dua sesi.
6. Periksa akses bukti bayar privat, transaksi dan rollback sebelum cutover. Tidak boleh menganggap CI sebagai E2E.
7. Sebelum produksi: lockfile, audit dependency, E2E, rate limiting, secure session refresh, email links, pagination, data reconciliation, production gateway dan database, maintenance/rollback, dan review privilege/RLS. APK internal belum dinyatakan lulus hanya karena web dibangun.

## Pemetaan topik magang
Arsitektur Android + web: satu Auth/Gateway/Data API, diagram di handbook. Commerce: cart, alamat, quote, checkout, order. Back-office: produk, pesanan, stok, pemasok, pengadaan, pembayaran. RBAC: pemeriksaan sesi + RLS + RPC, audit. Bukti: PR, CI, SQL read-only, UAT lintas klien; pisahkan hasil implementasi dan hasil tes.

## V2 development (not deployed)
See [audit and release gates](AUDIT-V2.md). The development branch has automatic Git deployments disabled via `web/vercel.json`. Run locally and GitHub Actions; deploy once after release review. Added red/white institutional design, catalog pagination/detail, CMS mission/services/hours, supplier create/edit and pending form controls. Existing allowlist remains mandatory. No production migration or data write.

V2 follow-up adds a private proof viewer for order owners and permitted staff via `/api/payment-proofs/[id]`: RLS lookup, validated object path, gateway sign, Supabase fallback, no-store. Approval and upload remain on Android until web E2E and payment validation.

## POS internal (kode pengembangan)
Lihat [POS dan pembukuan](POS-BOOKKEEPING.md). Membutuhkan migrasi 004_pos_bookkeeping.sql dan gateway baru pada lingkungan uji terpisah. Jangan memakai backend live untuk transaksi POS sampai release gate terpenuhi.

## Rekonsiliasi multi-kanal
`/admin/finance` memakai RPC 005 untuk POS dan marketplace bersama, hanya manager. Lihat FINANCE-INTEGRATION.md. Ini bukan laporan akuntansi final dan tidak memposting jurnal marketplace.

## UI assets
Original Android logo and pinned Tabler SVGs are included locally. See [UI research and release blockers](UI-RESEARCH.md). No public release yet.

## CMS revision / publication
Migration 006 adds private revision history, explicit publish/unpublish and safe anonymous catalog DTO. Public route requires both a published revision and KKMP_PUBLIC_SITE_ENABLED=true. Keep false until release/security review. No registration/allowlist bypass. Existing legacy gateway cost_price exposure remains a blocker; see UI-RESEARCH.md.

Migration 007 hardens HPP confidentiality and draft RLS; QA only. It intentionally aborts if any legacy HPP exists; the coordinated Flutter V2 warehouse RPC change requires the updated gateway. Do not release mobile or web independently before verifying compatibility.

Migration 008 implements central cross-channel journal for POS, newly tracked marketplace payments/completion and purchase receipts; existing marketplace history not auto-posted. Refund/settlement/legacy exceptions visible in /admin/finance; not final financial statements. QA only.

Migration 009 hardens manual proof submission/review and blocks direct manual payment status bypass. Web accepts JPG/PNG/WebP/PDF ≤3 MiB with byte signature check; proof stays private, approval requires matching amount, accessible file, human confirmation and note. Actual object-storage upload/read and bank reconciliation UAT remain mandatory. Failed upload-after-write may leave orphan file; implement retention cleanup before release.

Migration 010: guarded PO create/add/order/receive and physical stocktake create/count/complete/cancel, request replay protection, stale stock guard and inventory adjustment journal. Web operations workspace added. Direct legacy mutation and RPC grants removed; Android V2 repository updated, coordinated APK rollout required. Android currently generates a fresh request UUID per new UI attempt; network retry persistence still needs work. QA only.
