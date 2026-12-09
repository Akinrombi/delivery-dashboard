# Zenzora Vendor (Flutter)

Separate Android vendor app. It uses the same Supabase project and Zenzora design language as the Flutter customer app. The existing Vendor Web dashboard is not modified.

## Run locally
```bash
cd vendor_flutter
flutter pub get
flutter run --dart-define=SUPABASE_URL=https://glkutdkwbrjpiuqcmgwe.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY
```

Never put a service-role key in the app. GitHub Actions reads the repository secret SUPABASE_ANON_KEY. The Supabase project URL is configured in the workflow.

## Build
Push to flutter-vendor or run the Zenzora Vendor Flutter APK workflow manually. It generates Android files and uploads zenzora-vendor-debug-apk.

## Existing database tables
vendors, profiles, orders, menu_items, vendor_wallets, vendor_transactions and withdrawal_requests. No replacement tables are created. Existing RLS must remain enabled.

## Setup still required
- Enable Google provider and configure the OAuth client and redirect URI in Supabase before Google login will work.
- Uses the existing public vendor-menu-images bucket and owner-scoped policies for both menu and store photos.
- Added a secure owner-scoped payout-request INSERT policy which checks the available balance and pending requests. Requests still require admin processing; the app does not transfer funds.
- Realtime order updates work in-app. Customer push notifications need a server-side notification provider/function; this client does not falsely report that a push was sent.
- A 30-second timeout marks a new order cancelled with a Vendor response timeout reason. Verify the operational policy with the team before using this in production.

Android application ID: com.zenzora.vendor
