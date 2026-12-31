# Publishing a Mac update

Users install the universal DMG once. Automatic updates deliver the same prebuilt app in a ZIP. Only the release Mac needs developer tools. Updates use a publisher verification key pinned in the app, independent of Apple's code signing.

1. Increase `CURRENT_PROJECT_VERSION` in `project.yml`, regenerate with XcodeGen, refresh the release tag in the guides and review the public tree. Run `./script/build_and_run.sh --test`. Check the release output is isolated from other builds.
2. Run `./script/package.sh`. Use the output directory reported by the script. It contains `Capyko.app`, `Capyko.dmg`, `Capyko.zip` and `SHA256SUMS`. Verify both architectures and the mounted app.
3. Set `SPARKLE_BIN` to the bin folder of a verified Sparkle 2 tool distribution on the release Mac. Run `./script/sign-update.sh PATH_TO_OUTPUT`. It uses only the offline `sign_update` utility and the existing Keychain entry. The app ships no Sparkle library. Never export the signing secret into a repository, terminal output or CI. If the established Keychain entry is unavailable, stop. A fresh key cannot sign for existing clients.
4. Verify `mac-beta.json` with the previous app's verification material. Test the upgrade on an isolated copy, including the rollback backup and rejection of an altered archive. Review the intended commit and tag it `v1.0.0-beta.N` where N matches the build number.
5. Upload `Capyko.dmg`, `Capyko.zip` and `SHA256SUMS` to that GitHub prerelease. Verify public downloads match local checksums. Only then publish the exact `mac-beta.json` in `updates/` on the public main branch. Check that the signed feed and the published ZIP load without credentials.
6. Keep existing assets immutable. Fix problems with a new higher build instead of reusing an existing tag.

The signature binds the channel, build number and ZIP digest. The client constructs the download URL on the official repository. The public release feed contains neither executable instructions nor arbitrary download URLs.
