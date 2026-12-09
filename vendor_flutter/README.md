# Zenzora Vendor (Flutter)

Separate Android vendor app. It uses the same Supabase project and Zenzora design language as the Flutter customer app. The existing Vendor Web dashboard is not modified.

## Run locally
```bash
cd vendor_flutter
flutter pub get
flutter run --dart-define=SUPABASE_URL=https://glkutdkwbrjpiuqcmgwe.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY
```

Never put a service-role key in the app. GitHub Actions reads repository secrets SUPABASE_URL and SUPABASE_ANON_KEY.

## Build
Push to flutter-vendor or run the Zenzora Vendor Flutter APK workflow manually. It generates Android files and uploads zenzora-vendor-debug-apk.

## Existing database tables
vendors, profiles, orders, menu_items, vendor_wallets, vendor_transactions and withdrawal_requests. No replacement tables are created. Existing RLS must remain enabled.

## Setup still required
- Enable Google provider and configure the OAuth client and redirect URI in Supabase before Google login will work.
- Create Storage buckets vendor-menu and vendor-stores with authenticated owner-scoped upload policies before uploading photos.
- The current database only exposes vendor wallet read and payout-request read policies. Add a secure owner-scoped INSERT policy for vendor payout requests before enabling payouts.
- Realtime order updates work in-app. Customer push notifications need a server-side notification provider/function; this client does not falsely report that a push was sent.
- A 30-second timeout marks a new order cancelled with a Vendor response timeout reason. Verify the operational policy with the team before using this in production.

Android application ID: com.zenzora.vendor
