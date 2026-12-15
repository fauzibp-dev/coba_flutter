# Audit web KKMP Kerten — v0.2 internal / 15 Desember 2026
Baseline deployed Vercel: 8192198800e4c1f94037609d03dd05fb7aeff8d2 (READY), branch codex/kkmp-web. V2 is intentionally NOT deployed. Original Flutter/production and PR #11/#12 remain unchanged.

## Findings and release gates
| Priority | Finding | Remediation / evidence |
|---|---|---|
| P0 | Website must stay internal until SMTP, UAT-036, APK checkout, and reconciliation are proven | Existing UUID allowlist and noindex remain; no public flag yet. Separate Vercel target from DB cutover. |
| P0 | Session only one hour, no refresh/reset/callback; auth denial and outage look alike | Implement secure refresh with rotation, logout/revocation, verified redirects and negative E2E. No credentials in browser or repo. |
| P0 | RLS and RPC are authoritative; UI role is not authorization | Read-only audit confirms staff roles owner/admin/staff; suppliers and PO/stocktake use RLS; payment proof owner/store staff policy. Run customer/staff cross-store and anonymous tests, including direct gateway access. |
| P0 | Payment proof displayed only as metadata | V2 implements private read by proof ID through RLS, gateway resource authorization and legacy fallback; signed URL temporary, no-store. Approval remains disabled in UI; upload/submit and signed-file E2E still required. Existing payment mutation requires additional review before enabling in web. |
| P0 | Checkout quote & retry require concurrency testing | Existing create_checkout_v2 RPC unchanged; pending submit protection added; validate retry same UUID, cart update from Android, stale quote, oversell, canceled order and stock release. |
| P1 | Green generic template; weak hierarchy; huge login tagline | Red/white institutional layout; restrained typography, product detail, status & navigation, accessible focus, sidebar, responsive screens. Illustration explicitly not actual photograph; replace with approved real asset. |
| P1 | Search limited to newest 100 | Server-side search & category before page limit, stable sort, 24 items + lookahead. Test real gateway filters. |
| P1 | CMS six text fields, no publication controls | Added mission/services/hours; preview remains private; add draft/published versions, approved logo/photos, news, editors and audit before opening public route. No invented legal/management data. |
| P1 | Operations mostly read-only | Supplier create/edit wired to existing RLS; stocktake progress shown. PO creation/receipt, shipment, settings, inventory adjustments & count/finalize still need UI and transactional UAT. |
| P1 | Products admin add only, no image/variants or safe edit | Implement safe editing using existing RPC with reviewed stock semantics, images/variants, categories, import/export, and audit. |
| P1 | No returns/chat/promotions/notifications in web | Inventory Android contracts and add parity with same RPC, not duplicate tables. |
| P1 | Dashboard counts at most 100, not turnover | Build verified period summaries and reporting; distinguish payment/revenue vs order amount. |
| P2 | Lockfile not committed; CI not reproducible | Obtain CI artifact and commit reviewed lockfile; switch npm ci. Current workflow still npm install. |
| P2 | Catch-all page and giant module | Extract UI shell & submit; next split catalog/cart/admin routes, use proper 404/403, loading/error boundaries and test accessibility. |
| P2 | No public SEO or publication | Keep noindex; public CMS must use explicit published DTO, anonymous read only, catalog projection excludes cost_price, PII and private files. Validate anonymously before enabling. |

## Deployment policy
This branch includes web/vercel.json with git.deploymentEnabled=false to prevent automatic deployments. Do not merge or release before explicit review and all P0 tests. Do not trigger Vercel builds for iteration; GitHub Actions and local dev are the verification environment. Final release must use pinned SHA and appropriate env; production DB cutover separate. No data writes or migration in this audit.

## Acceptance / evidence
- Baseline login worked according to user, not independently replayed.
- Check mobile 360/768 and desktop 1440, keyboard tab, no horizontal overflow except wide tables, contrast.
- Catalog: search older product, invalid filter, empty, page boundary, detail disabled for archived, variant/stocks consistent with Android.
- CMS: edit mission/services/hours, reload, verify customer cannot mutate.
- Supplier: create and edit own store, attempt foreign store and mismatched supplier id; verify Android reads same row; test with disposable data only.
- Orders/checkout: pending button, single request id, duplicate request, wrong role, failed payment; confirm database records and rollback.
- No public access until feature and RLS review. Need actual approved photos/logo and real content from cooperative management.

Private payment proof tests: own proof succeeds, other customer/store fails, missing/legacy paths handled without exposing keys, signed URL expires. No payment approval is exposed in v0.2 UI. The signed URL is bearer access for its lifetime; never log or share it.

## POS / pembukuan
Lihat POS-BOOKKEEPING.md. Audit staging: 62 tabel bisnis, tidak ada POS/shift/journal; tiga produk aktif HPP kosong. Fondasi baru private schema dan RPC, stok bersama; tidak boleh rilis sebelum UAT dan rekonsiliasi. Vercel tetap tidak deploy.

## Manual proof update
009 QA: strict proof path, unique retry, pending order and amount validation, reject duplicate pending, approval only matching pending payment, direct status bypass blocked. Web private upload/review implemented; storage E2E and actual reconciliation still not verified. File header checks are not malware scanning. Android and gateway require coordinated release.

010 operations: guarded mutation RPCs, direct DML revoked, PO and physical stocktake forms, inventory adjustment accounting. Android V2 repository coordinated; physical count now includes reserved quantity and manager finalizes. Need mobile copy/role UAT, durable retry UI, concurrent stocktake race testing and release migration review.
