# Arsitektur pembukuan terpadu KKMP Kerten

Keputusan: satu sistem akuntansi, multi-kanal. POS, marketplace Android dan web, pembelian, persediaan, retur, pengeluaran, kas/bank dan SHU berada dalam satu cakupan pembukuan; bukan menjumlahkan laporan terpisah sebagai laba.

## Temuan kontrak aktual
- Marketplace berbagi orders, order_items, payments, refunds. Belum ada penanda Android/web yang andal atau snapshot HPP pada order_items. Jangan menebak kanal historis atau menggunakan cost_price saat ini untuk HPP transaksi lama.
- create_checkout_v2 melakukan reservasi transfer atau pengurangan stok COD; belum berarti pendapatan. verify_manual_payment_proof menandai pembayaran sebelum penyerahan. admin_update_order_status menandai COD paid saat completed. Refund dicatat oleh superadmin_update_return_status; transisi order langsung ke refunded bisa tidak membuat record refunds. Temuan harus direkonsiliasi, bukan diposting otomatis.
- Migrasi 005 menyediakan rekonsiliasi baca-saja berdasarkan paid_at, completed_at refund, dan tanggal pembuatan order, dengan zona WIB dan izin owner/admin/Super Admin. Tidak membuat jurnal online palsu, tidak menyatakan settlement bank, tidak menghitung laba gabungan.

## Target jurnal terpusat
Satu chart of accounts, journal headers/lines, source events dengan unique(source_system,source_id,event_type,version), posting atomik atau transactional outbox, reversal bukan hapus, period lock. POS journal lama dipetakan sekali dengan referensi asli; transaksi marketplace diposting oleh backend bersama bukan oleh masing-masing klien.
- Pembayaran transfer sebelum penyerahan: debit clearing pembayaran/kas terverifikasi, kredit uang muka pelanggan. COD: piutang/clearing sesuai bukti penyerahan dan penerimaan; jangan menduplikasi pembayaran.
- Penyerahan/penjualan: debit uang muka/piutang, kredit penjualan neto dan akun ongkir sesuai kebijakan; HPP dari snapshot biaya pada saat mutasi stok, bukan harga sekarang. Kebijakan pengakuan pendapatan harus disetujui bendahara.
- Pembatalan sebelum pembayaran: lepaskan reservasi, bukan refund fiktif; refund aktual: balik uang muka/penjualan sesuai tahap, kredit kas/clearing atau utang refund sampai dibayar. Retur stok hanya barang yang benar-benar diterima, gunakan HPP asli.
- Pengadaan: penerimaan persediaan vs utang/kas; pembayaran pemasok melunasi utang. Pengeluaran operasional, settlement bank/QRIS, modal dan saldo awal harus tercatat. Shift kas awal/akhir bukan penjualan.
- Integrasi Android/web: identitas source_id tetap; untuk transaksi baru tambahkan channel tervalidasi jika diperlukan; transaksi lama diberi online-unspecified. Rekonsiliasi order/payment/refund/stock/journal dengan drill-down, exceptions dan audit. Laporan neraca, laba rugi, buku besar, arus kas, SHU baru boleh dirilis setelah saldo awal, biaya historis, metode valuasi dan kebijakan disetujui.
- UAT: transfer dibayar sebelum barang dikirim, COD selesai, pembatalan belum bayar, refund sebagian/penuh, retry event, race stok POS vs marketplace, settlement bank, transaksi lintas periode, dan role lintas toko. Tidak boleh membuat transaksi uji pada database aktif.

## Release
Migrasi 005 setelah 004; QA terisolasi, gateway V2 harus mengizinkan RPC. Tidak deploy Vercel otomatis. Jangan terapkan migrasi pada database aktif sampai review dan persetujuan rilis.

## Implementasi 008: jurnal terpadu awal (QA)
Private kkmp_finance.postings is canonical cross-channel reporting ledger. POS journals mirror once by immutable source row ID. Marketplace orders inserted after migration are tracked, HPP snapshotted from private product cost at checkout. Paid payment posts clearing vs advance/receivable; completion recognizes net goods and shipping separately plus HPP only when all snapshots exist. COD completion before payment is receivable then clearing. Existing marketplace orders are never auto-backfilled. Refund events flagged for manual review because legacy return RPC may restore all quantities and mark full refund; no unsafe reversal. Procurement receive RPC posts actual receipt inventory vs goods received not invoiced by movement ID. No bank settlement claimed. Manager-only period report shows entries/account mutations/exception queue. No official balance sheet/SHU until policy, legacy backfill, opening balances, refunds and other release gates are approved. Accounting policy (completion recognition and snapshot costing) is provisional, not professional signoff. Do not run against live before UAT and review.
