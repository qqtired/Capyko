# Publishing a Mac update

Users install the universal DMG once. Automatic updates deliver the same prebuilt app in a ZIP. Only the release Mac needs developer tools. Updates use a publisher verification key pinned in the app, independent of Apple's code signing.

1. Increase `CURRENT_PROJECT_VERSION` in `project.yml`, regenerate with XcodeGen, refresh the release tag in the guides and review the public tree. Run `./script/build_and_run.sh --test`. Check the release output is isolated from other builds.
2. Run `./script/package.sh`. Use the output directory reported by the script. It contains `Capyko.app`, `Capyko.dmg`, `Capyko.zip` and `SHA256SUMS`. Verify both architectures and the mounted app.
3. Set `SPARKLE_BIN` to the bin folder of a verified Sparkle 2 tool distribution on the release Mac. Run `./script/sign-update.sh PATH_TO_OUTPUT`. It uses only the offline `sign_update` utility and the existing Keychain entry. The app ships no Sparkle library. Never export the signing secret into a repository, terminal output or CI. If the established Keychain entry is unavailable, stop. A fresh key cannot sign for existing clients.
4. Verify `mac-beta.json` with the previous app's verification material. Test the upgrade on an isolated copy, including the rollback backup and rejection of an altered archive. Review the intended commit and tag it `v1.0.0-beta.N` where N matches the build number.
5. Upload `Capyko.dmg`, `Capyko.zip` and `SHA256SUMS` to that GitHub prerelease. Verify public downloads match local checksums. Only then publish the exact `mac-beta.json` in `updates/` on the public main branch. Check that the signed feed and the published ZIP load without credentials.
6. Keep existing assets immutable. Fix problems with a new higher build instead of reusing an existing tag.

The signature binds the channel, build number and ZIP digest. The client constructs the download URL on the official repository. The public release feed contains neither executable instructions nor arbitrary download URLs.

## Protected board acceptance

A successful owner check can be followed by a login Keychain prompt. Application activation can arrive after the Keychain reply. Test confirmation on a synthetic board, delayed activation across the Keychain prompt, cancellation and repeated opening. On an accessory app, macOS can return keyboard focus to the app underneath. Verify that an explicitly authorized tab opens on the same visible shelf even without a key-window callback. Also try hiding the panel, changing tabs, switching to a third app and locking the screen during authentication. No stale request should reveal a card. Check the first opening separately from any later clicks while the timer is running. For hardware verification, use a throwaway board with the owner's explicit participation. Never log any clipboard contents, board names or credentials.

Compare the times of the OS prompt and the app's return to the requested tab. With owner participation, distinguish the owner check from login Keychain ACL prompts using only constant event categories. Never assume an ad hoc rebuild has the same Keychain identity. Verify device envelope creation and a cold reopen on supported hardware. Without participation, report these checks as pending. Do not equate synthetic activation with a physical login.

Exercise a return before expiry, a second private tab, manual lock and expiry while viewing a card. Use TEST_RUNNER_CAPYKO_TEST_REAL_TIMEOUT=1 for the five-minute run. Check cancellation and re-authentication for Remove Protection both with and without a timer. Verify the restored board position, contents and export behavior after reopening. Run these checks on synthetic data only.

When a protected card is selected, test the actual AppKit mouse-down path. A single click must update selection before a possible double click. Press Space, change cards by click and arrow keys, and verify that the same child panel follows its card at the bottom and sides. Confirm that expiry and tab changes remove the preview content and the private copy never enters history.

## Update settings checks

Pass isolated bindings and handlers to UpdateSettings for screenshots. For a live update test, give AppUpdates its own temporary UserDefaults suite and a disposable copy of the previous release. An alternate home directory alone does not isolate preferences for the same bundle identifier. Avoid AppUpdates.shared in test tools. Check the original app settings before and after the test. Exercise cancellation, retry, installation on normal exit and a fresh check on the new version.
