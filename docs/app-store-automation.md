# Automatic App Store releases

The workflow is inactive until explicitly enabled. Once enabled, each successful `Default` Xcode Cloud build of `main` becomes eligible for App Review and automatic release after approval. While a version is under review or awaiting release, newer builds remain in TestFlight; the latest eligible build is submitted after the previous version finishes. Existing submissions are never withdrawn or replaced. [Apple review states](https://developer.apple.com/help/app-store-connect/reference/app-information/app-and-submission-statuses/)

## Versions and release notes

Xcode Cloud's gated post-clone script sets **the app and its widget and share extensions** to `0.4.<Cloud build number>` and matching build number. For example, Cloud build 23 becomes `0.4.23 (23)`. The source project is unchanged outside the temporary Cloud checkout. Change `version_prefix` in `release/app-store.json` for a new major/minor series; it must remain higher than previous releases. The submission job verifies the actual uploaded marketing and build versions. [Xcode Cloud variables](https://developer.apple.com/documentation/xcode/environment-variable-reference)

The exact default What's New text is `- Small bug fixes`. For significant changes, update `whats_new` before merging; optional `localized_whats_new` entries override it by locale, for example `en-US`. Notes are read from the **archived commit**, including when another merge happens during review. Every existing localization receives notes. [Apple guideline 2.3.12](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata)

## Activation checklist

- [ ] Obtain explicit approval for the release policy above, credential storage and the following live settings.
- [ ] Supply the original App Store Connect `jaz` App Manager `.p8` key securely. GitHub Actions secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY`. The key is never committed. If the original `.p8` is unavailable, separately approve creating a dedicated `jaz-ios-release` App Manager key. Save the one-time download into the repository's gitignored `runs/appstore-release/AuthKey_<KEY_ID>.p8`; after credential-storage approval, upload with `gh secret set ASC_PRIVATE_KEY < runs/appstore-release/AuthKey_<KEY_ID>.p8` from that repository. Set the other two secrets from the selected key's ID and issuer ID. [Apple API keys](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/)
- [ ] Keep the Xcode Cloud `Default` Archive action's distribution preparation at **App Store Connect**; internal TestFlight distribution can remain. Set its environment variable `APP_STORE_ARCHIVE_ENABLED=true`. [Apple distribution preparation](https://developer.apple.com/documentation/xcode/configuring-your-first-xcode-cloud-workflow)
- [ ] Set GitHub repository variable `APP_STORE_MIN_BUILD_NUMBER` to the first **future** Cloud build that will contain this source and run with archive versioning enabled. Choose the number from live Cloud state at activation; do not use an old build such as 22.
- [ ] Run the GitHub **App Store submission** workflow manually with **Submit for review unchecked**. This mode cannot mutate Apple data and works while submission is disabled. If a prior release is pending, it reports that gate first; archive selection is checked after that release finishes.
- [ ] Set GitHub repository variable `APP_STORE_SUBMISSION_ENABLED=true`. From that point the configured future builds may be submitted and published automatically after Apple approval. There is no further per-build approval prompt. [Apple release options](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/select-an-app-store-version-release-option/)

The current `0.4.0` submission stays unchanged. No existing build is enrolled merely by publishing this source. Two explicit gates are required: Cloud archive versioning and GitHub submission activation.

## Trigger, recovery and stopping

Apple's successful archive GitHub check wakes the serialized job. An hourly retry at minute 17 UTC (`17 * * * *`) also handles processing delays, releases completing and check events suppressed by GitHub. Eligible builds may wait for that fallback; scheduled jobs may run later than their nominal time. Manual dispatch is read-only by default. [GitHub check events and schedules](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows)

The runner accepts only successful complete `Default` builds from `main` whose source commit is in current main history, whose iOS build is valid and App Store eligible, and whose version matches the stamp. It requires an answered encryption declaration and, for non-exempt encryption, an approved export declaration; it never invents either. Apple validates remaining required metadata, screenshots, review information and agreements when submission is requested. Any rejection or validation failure appears as a failed Actions run with Apple's error. Fix the stated requirement in App Store Connect before retrying. [Apple review submissions](https://developer.apple.com/documentation/appstoreconnectapi/review-submissions)

The runner reads upload metadata from App Store Connect Builds using the build IDs linked by Xcode Cloud. When Cloud has no linked IDs, it looks up the exact app, iOS version and build number stamped by the successful Cloud run. [Apple Builds API](https://developer.apple.com/documentation/appstoreconnectapi/get-v1-builds)

Retries reuse a matching attached build/version and review item after an interrupted request, even if newer builds arrive. Unrelated drafts or review items require manual attention. There is no automatic withdrawal, cancellation or re-submission of a rejected release. [Apple submission API](https://developer.apple.com/documentation/appstoreconnectapi/patch-v1-reviewsubmissions-_id_)

To stop future submissions, clear `APP_STORE_SUBMISSION_ENABLED` or set it to `false`. A job already running or a version already submitted is unaffected; inspect Actions and App Store Connect before making further changes.

## Local checks

`python3 -B -m unittest discover -s scripts/tests -v` tests the production API client and submission path without contacting Apple, including actual OpenSSL JWT signature verification, initial-review preservation, eligibility/compliance gates, notes, and retries after accepted requests lose their response. Live API authentication and an actual stamped Cloud archive require the approved credentials and live activation steps above.
