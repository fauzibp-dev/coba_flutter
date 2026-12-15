# Release gate — V2

- Production remains on the existing deployment. Do not deploy until coordinated QA gateway, Android APK and web integration tests pass.
- Catalog metadata editing in web never overwrites inventory; new products start at zero. Legacy Android absolute-stock editing is not yet migrated, and web variant/category/media management remains incomplete.
- Unified journal covers new POS, marketplace checkout payments/completion, purchase receipts and physical inventory adjustments. Legacy orders, opening balances, settlement, returns/refunds, supplier liabilities reconciliation, final financial statements and accounting policy are not certified.
- QA SQL fixtures were rolled back; they are not real payments. Browser/device tests, genuine storage uploads, concurrency/load checks and cross-store role matrix still required. Auth reset/SMTP, account lifecycle and public-site content/photo approval remain outstanding.
- One pre-existing active stocktake was preserved; resolve before production migration. Migration 007 intentionally rejects non-null legacy HPP or public drafts. Verify fresh production snapshot and compatibility before any migration.
- Vercel automatic deployments disabled on V2. No public launch or migration of live databases approved yet.

- 014: category create/edit and variant metadata forms now available, guarded by store-manager RPC, request UUID, and stock/reservation checks. Product-level cost remains shared across variants; historical Android stock editing contracts and concurrent checkout/variant state transitions require coordinated UAT. No destructive deletion or automatic stock transfer. CMS/photos/SEO implemented; storage and real gateway UAT remain outstanding.

- Original product media verified against object storage listings: both existing image paths exist in active staging and inherited QA storage. This verifies presence, not HTTP rendering. Shared catalog photo component falls back to another photo on load failure; no invented stock images. `cd web && npm run qa:gateway` runs the explicit read-only isolated QA HTTP gate (health, catalog, CMS, access denials, real image fetch); execute only after installing latest gateway. GitHub backend CI packages the gateway ZIP for QA deployment. No secrets or Vercel deployment in smoke script.
