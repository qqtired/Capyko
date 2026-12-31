# Install Capyko on a Mac

[Download Capyko.dmg](https://github.com/qqtired/Capyko/releases/download/v1.0.0-beta.14/Capyko.dmg) · [Release and checksums](https://github.com/qqtired/Capyko/releases/tag/v1.0.0-beta.14) · [Русская инструкция](../README.ru.md)

The disk image contains ready-to-run Capyko 1.0.0 Beta 14 for macOS 14 or newer on both Apple silicon and Intel. Installation and updates use no Xcode, Homebrew or Apple Developer membership. This is a free, ad-hoc signed beta with no Apple notarization.

## Request for a local AI agent

> Install the official Capyko.dmg from https://github.com/qqtired/Capyko as described in docs/INSTALL_AGENT.md. Use the prebuilt release. Verify its checksum, preserve my history and settings, avoid duplicate copies, and leave all security approvals to me. Open Capyko and show me how to enable automatic updates.

## Installation checklist

For an owner or an assistant with local Mac access. An ordinary browser chat can provide guidance but cannot install the app.

1. Check the Mac meets the requirements. Look for an existing Capyko in Applications, the user's Applications folder and running applications. If build 14 or later is present, use it. If several copies or a custom installation exist, ask which to use. Leave developer builds, history, preferences and clipboard contents alone.
2. Use the official release linked above. Download `Capyko.dmg` through the normal browser or have the owner provide the downloaded image. Compare the output of `shasum -a 256 Capyko.dmg` with the Capyko.dmg entry in [SHA256SUMS](https://github.com/qqtired/Capyko/releases/download/v1.0.0-beta.14/SHA256SUMS) and the GitHub release digest. Stop if they differ.
3. Open the image. Verify the Capyko bundle using `codesign --verify --deep --strict` with its actual path. Check `Contents/Info.plist` for identifier `solutions.tired.Capyko` and build `14`. This checks bundle consistency, not Apple approval.
4. For a first install, drag Capyko into Applications. For an older installation, have the owner quit it normally and approve replacement in the same folder. Never remove the data directory. Eject the image. Open the installed app, not the copy inside the disk image.
5. The first launch may be blocked because Apple has not verified the developer. If the owner trusts this specific download, they can review Apple's [Open Anyway instructions](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security**. Leave this decision and any password entry to the owner. Never remove quarantine, change system-wide security settings or automate approval. Stop on damage, malware, revocation or management-policy warnings.
6. Confirm the installed path, build and menu-bar icon. Leave clipboard, Accessibility and update choices to the owner. If approval is pending, report that state instead of claiming the app launched.

## Updates

Enable **Automatically update on quit** during setup or open **Settings → About → Updates**. On a Russian Mac use **Настройки → О приложении → Обновления**.

With permission, Capyko checks GitHub once a day while running. The app verifies a publisher signature, the downloaded ZIP's SHA-256 digest and the app bundle before installing on a normal quit. Reopen Capyko to use the update. A previous app bundle is kept as a hidden backup. macOS can request approval or permissions again. No AI agent needs to keep running.

From Beta 13 or earlier, install this release once using the DMG. If an automatic check fails, retry from Updates. If the Applications folder is read-only, use the manual installer with the owner's help. Do not disable system protections.
