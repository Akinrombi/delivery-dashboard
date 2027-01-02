# ZENZORA Google Play readiness

**Audit date:** 2 January 2027  
**Status:** Preparation in progress — no app has been submitted to Google Play and no approval is claimed.

## App inventory

| Service | Current implementation | Play Store status |
|---|---|---|
| Customer | Flutter application in `Akinrombi/Zenzora-Customer-App-V2`; Render also hosts the customer web experience | Android CI generates the native project and passes Flutter analysis/tests, but the latest release APK job failed during Android Lint analysis in the `firebase_core` dependency. No verified signed release AAB yet. |
| Rider & Driver | Partner web app/PWA plus Android WebView wrapper | Android wrapper targets API 36 and builds successfully as a debug APK; no signed release AAB yet |
| Vendor | Vendor web dashboard/PWA | No verified native Android release project/AAB yet; repository contains an Android source-inspection ZIP that still needs source extraction and review |
| Admin | Secure web dashboard | Internal web tool; no Android app currently planned |

## Work completed

- Customer, Rider/Driver and Vendor web experiences now link to the public ZENZORA Privacy Policy and account-deletion request page.
- Customer, Rider/Driver and Vendor profiles/settings submit account-deletion requests from inside the app through the Supabase Edge Function.
- External account-deletion and privacy request page is available without requiring the app.
- Supabase Edge Function request-privacy-action is active. It validates request type, service and email, applies basic duplicate/IP-hash rate limiting, and stores requests without exposing the service-role key.
- Public account_privacy_requests has RLS enabled. Anonymous users cannot read the table. Authenticated reads/updates are restricted by the existing public.is_admin() check.
- Admin panel has a privacy request review queue.
- Customer and Rider/Driver PWAs have manifests and safe app-shell service workers. API/auth requests and query-string navigation URLs are not cached.
- Vendor service worker no longer caches navigation URLs with query strings.
- Rider Android wrapper now targets API 36, shows a location disclosure before requesting while-in-use location, limits WebView geolocation to the trusted partner host, and supports the system file picker for identity/vehicle document uploads.
- Rider Android CI build passed. The current build is a debug preview only because no upload keystore is configured.
- Eight privileged database functions that were executable by anonymous users had PUBLIC/anon execution revoked. Signed-in permissions required by the app were retained.
- Supabase security scan returned no critical findings in the previous documented scan. The latest connected advisor check on 2 January 2027 reports warnings for 85 authenticated-executable SECURITY DEFINER functions, 20 RLS initialization-plan findings, 41 multiple-permissive-policy findings, one public-schema extension, and disabled leaked-password protection. These are review findings, not proof that every function is exploitable; function authorization must be inspected individually.
- Leaked-password protection is currently reported disabled; confirm current plan eligibility and settings in Supabase before treating this as a release control.

## Customer Flutter build evidence

- Primary source repository: https://github.com/Akinrombi/Zenzora-Customer-App-V2
- The repository contains a separate `maintenance/pin-flutter-3.50.4-api36-ci` branch for SDK/API-level maintenance.
- The latest checked permission-minimisation pull request (#7) passed Flutter analysis and Dart tests, but the Android release APK step failed in `firebase_core:lintVitalAnalyzeRelease` with an Android Lint internal `NoSuchMethodError` while analysing `FlutterFirebaseCorePlugin.kt`. The AAB step was skipped as a result.
- The maintenance branch currently has no associated push workflow run, so its pinned toolchain has not yet been validated by CI.
- Do not describe the customer Android release build as passed until the Gradle/Android Lint toolchain issue is resolved and both APK/AAB outputs are verified.

## Privacy and account deletion

Public URLs:
- https://zenzora-company.onrender.com/privacy.html
- https://zenzora-company.onrender.com/delete-account.html

The account-deletion workflow is currently a request and manual-review process, not instant automatic deletion. This is deliberate: user accounts are linked to orders, ride history, package safety records, vendor records, wallets, payouts, refunds and other data. Some financial, fraud and safety records may need to be retained or anonymised. Do not mark a request complete until account ownership is verified, personal data is deleted or de-identified where appropriate, and any retained records are documented.

The request form and admin queue have been deployed, but a real end-to-end submission and deletion-processing test with an authorised admin account is still required.

## Android release blockers

1. Customer app: resolve the Android Lint/Gradle toolchain failure in the release build, verify the APK and signed AAB, and test login/app lifecycle on real Android devices.
2. Vendor app: extract and inspect the Android source ZIP, then establish a reproducible Android build and signed AAB.
3. Rider/Driver app: configure the upload keystore secrets and produce a signed release AAB. Existing package ID ng.quickeats.rider was retained to avoid breaking a possible existing Play listing; verify it against Play Console before first upload.
4. Rider location: current wrapper requests while-in-use location only. If continuous GPS while the app is backgrounded is a required feature, implement and test a compliant native foreground location service and the related Play Console declaration before requesting background location.
5. Test all flows on real Android devices: sign-in, file uploads, location permission denied/granted, active jobs, payments, account deletion and app lifecycle.
6. Complete Play Console store listing, app access instructions, content rating, Data Safety declarations, privacy-policy URL, account-deletion URL, app signing and release tracks.

## Information still needed from the owner

- Whether the Play Console developer account is personal or organisation, and whether any of these package IDs have already been published.
- The verified developer/legal entity name and public privacy contact details to use in the policy and store listing.
- The vendor Android source in an extractable project form if the ZIP cannot be opened from the repository connector.
- The upload keystore and credentials, kept private and added as GitHub Actions repository secrets.

## Google Play policy notes

- From 31 August 2026, new apps and updates must target Android 16 (API 36) or higher for standard Android apps.
- Apps that allow account creation need in-app account deletion initiation; provide the external web deletion route as an additional path, not a replacement.
- New personal developer accounts created after 13 November 2023 must complete the required closed test with at least 12 opted-in testers continuously for 14 days before applying for production access. Organisation accounts are not subject to that specific personal-account testing rule.

## Forward compatibility: Android 17 and adaptive quality

Google's November 2026 adaptive-quality roadmap sets two upcoming milestones for standard Android apps:

- **April 2027:** dedicated foldable screenshots are required for new apps and updates, and baseline Tier 3 adaptive-quality support takes effect.
- **August 2027:** new apps and updates must target Android 17 (API 37); large-screen orientation and resizability opt-outs are removed for apps targeting API 37.

Zenzora should begin testing customer and vendor layouts at compact phone, tablet and foldable widths. Preserve existing phone layouts, support resizing and rotation, and capture genuine foldable screenshots before the April submission milestone. Do not raise the target SDK to a preview level early without a dedicated compatibility test plan.

Source: https://developer.android.com/blog/posts/prepare-your-app-for-the-resizability-and-orientation-changes-in-android-17
Source: https://developer.android.google.cn/blog/posts/google-play-adaptive-quality-standards?hl=en

## Flutter release planning

Flutter's published 2027 release schedule lists a February stable release with a 5 January 2027 branch cutoff. Keep the customer app pinned to its tested stable toolchain while monitoring the next stable release; upgrade only after the Android Lint failure is understood and CI passes on the candidate SDK.

Source: https://docs.flutter.dev/install/archive
