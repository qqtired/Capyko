<p align="center">
  <img src="App/Resources/Assets.xcassets/Capybara.imageset/Mark@2x.png" width="110" alt="Two overlapping capybaras">
</p>

<h1 align="center">Capyko</h1>

<p align="center">
  <strong>A visual clipboard history for Mac.</strong><br>
  Find a screenshot by a word inside it, preview a card with Space, or fill in a saved reply.
</p>

<p align="center">
  <a href="https://github.com/qqtired/Capyko/releases/download/v1.0.0-beta.24/Capyko.dmg"><strong>Download the Mac beta</strong></a> &nbsp; · &nbsp;
  <a href="https://github.com/qqtired/Capyko/releases/tag/v1.0.0-beta.24">Release notes</a> &nbsp; · &nbsp;
  <a href="docs/INSTALL_AGENT.md">Installation guide</a> &nbsp; · &nbsp;
  <a href="PRIVACY.md">Privacy</a>
</p>

<p align="center">macOS 14+ &nbsp; · &nbsp; Apple silicon and Intel &nbsp; · &nbsp; English and Russian &nbsp; · &nbsp; MIT</p>

![Capyko’s clipboard shelf with a favorite note, train ticket, color, code, reply template and image](https://raw.githubusercontent.com/qqtired/Capyko/v1.0.0-beta.13/docs/shelf-en.png)

## Get started

1. Download the [universal DMG](https://github.com/qqtired/Capyko/releases/download/v1.0.0-beta.24/Capyko.dmg), drag **Capyko** into **Applications**, then open the installed copy. No Xcode required. The welcome screen shows sample cards. Finish setup to start recording your copies.
2. Copy a few things with **⌘C**. Press **⇧⌘V** to open the shelf above the Dock. If that shortcut is already taken, choose another in **Settings → Shortcuts**.
3. Start typing, or move through the cards with **←** and **→**. Press **Space** to preview. The preview follows your selection.
4. Double-click a card or press **Return** to copy it. Back in your previous app, press **⌘V**. You can enable direct paste in **Settings → Pasting**.

> [!IMPORTANT]
> This beta is ad-hoc signed and has not been notarized by Apple. [Gatekeeper](https://support.apple.com/en-us/102445) may block it. You can also [build Capyko locally](#build-from-source). The release includes a [SHA-256 checksum](https://github.com/qqtired/Capyko/releases/download/v1.0.0-beta.24/SHA256SUMS).

If macOS cannot verify the developer, review the [first-launch and installation guide](docs/INSTALL_AGENT.md). The decision to open a trusted download belongs to you.

### Automatic updates

Turn on **Update on quit** in **Settings → About** or enable automatic updates during setup. Capyko checks GitHub once a day while running, verifies the publisher signature and the downloaded application, and installs the update when you quit. Reopen Capyko to start the new version. Beta 13 users need to install the DMG once. Updates require no developer tools.

For a manual update, go to **Settings → About** and click **Check now**. If an update is ready, select **Quit and update**, then reopen Capyko. On builds 14–22, open **Updates** first. Hiding the shelf keeps the app running.

### Language and creator

Click the Capyko menu bar icon and choose **Language**. Pick English, Русский or System default. Your choice takes effect immediately and persists across launches. The same setting appears during setup and under **Settings → General**.

Find the [creator’s Telegram channel](https://t.me/tiredaboutai) and [Roman Smirnov’s website](https://tired.solutions/) at the bottom of **Settings → About**.

## Snippets, shelf placement and private boards

- **Snippets** is available from the menu bar and the speech bubble on the shelf. Add a trigger and its reply, turn on expansion in Capyko and type `(greeting)` in the test field. Enable external expansion separately and allow Accessibility to use it in supported editors. Password fields and ambiguous fields are skipped.
- In **Settings → Appearance → Position**, choose the bottom, left or right edge. Drag the inner edge to resize. Pin the shelf to keep it open when you copy something or switch apps. Press Escape or the panel shortcut to dismiss it deliberately.
- Right-click a board, choose **Protect Board** and confirm above the tab. Touch ID or your Mac password opens that board for five minutes. The countdown stays on its tab when you switch boards. Right-click for **Lock Now** or **Remove Protection**. Removing protection always requires a fresh confirmation. The board keeps its position and its cards are included in normal exports again.
- Protected boards use the same cards as the rest of the shelf. Press **Space** for the floating preview, including macOS Quick Look for files. Click another card or use the arrow keys to browse. **Space** or **Escape** closes the preview. Press **⌘N** to add private text.
- Choose **Settings → Appearance → Panel color** for six tints, a custom color or the system background. The shelf previews your choice as you go.
- Use **Protected Boards** in the macOS menu bar to manage old boards. Rename a hidden Beta 15 board there to make its tab visible. The first unlock on a new build can require additional login Keychain approvals.
- Protected cards leave history, regular boards, favorites, search, recent items, the queue and regular exports. Copying makes the item available on the Mac clipboard for pasting. It stays out of Capyko history. [Read about protected board storage](PRIVACY.md).

## Find a screenshot by what it says

Remember the word **platform** but not the filename? Enable **Settings → General → Search text in images**. Capyko uses Apple Vision to read English and Russian on your Mac. Search can then find the ticket below even if you never named it.

<img src="https://raw.githubusercontent.com/qqtired/Capyko/v1.0.0-beta.13/docs/search-en.png" width="748" alt="Searching for platform finds a screenshot of a ticket marked Platform 4">

The index builds in the background, one image at a time. On battery power, new copies take priority and older images wait for power. Turning the setting off clears the text index and keeps the images.

You can also search for a type like **image**, a filename, or an extension like **.png**. Combine filters for source app, date and board.

## Keep favorites close

- **Click the star above the divider** to fold your favorites into a counter. Click the counter to bring them back. History and each board remember their own setting. Search includes folded cards.
- **Drag a card onto a board** to keep it. The badge on the card shows its board and any favorite star on that board. Removing a card from history keeps it on its boards.
- **Copy the same thing again** to move its existing card up in its group. Titles, stars and board memberships stay with it.
- **Drag the top edge** of the shelf to resize the cards. Double-click the edge to restore the default height.

## Write a reply once

<img src="docs/reply-en.png" width="460" align="right" alt="A reply template with fields for a name and a pickup day, plus a preview of the message">

Press **⌘N** and enable **Template with fields**. Write a message like this one.

> Hi {name},<br>
> Your photos are ready. See you on {day}!

Save with **⌘S**. The next time you open the card, fill in the fields with **Tab** and check the preview. Capyko copies the finished reply and keeps the original template unchanged.

Add a template to a board to protect it from automatic cleanup.

<br clear="both">

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| **⇧⌘V** | Show or hide the shelf |
| **←** / **→** | Browse cards |
| **Space** | Open or close the preview |
| **⌘F** | Search the current board or history |
| **⌘G** / **⌘[** | Show a match in history or return to results |
| **⌘1…9** | Switch between history and the first eight boards |
| **⌘D** | Toggle a favorite in the current view |
| **⌘C** / **⌥Return** | Copy the selection or use only its text |
| **⌘N** / **⌘E** / **⌘R** | Create, edit or rename a card |
| **⌘J** | Combine selected text cards or compare two entries |
| **⇧⌘C** | Toggle the paste queue |
| **⌘Z** | Undo a card removal in the current session |
| **⌘,** | Open Settings |

## Your data stays on your Mac

Capyko uses a local SQLite database. No account, cloud sync or analytics. Link previews are off by default. If you enable them, Capyko may contact the sites you copy.

- Pause recording from the shelf for **5 minutes**, **30 minutes**, or until you resume. Exclude sensitive apps in **Settings → Privacy**.
- Set a retention period, card count or storage limit in **Settings → History**. Check the estimated removals before applying a size limit. Favorites and board cards are protected.
- Export a Capyko archive or import a Copy JSON export. File cards store paths. The database and archives are not encrypted by Capyko.
- Grant **Accessibility** only if you want direct paste, automatic queue advance or Control-key remapping. Some apps leave passwords unmarked. Pause recording before copying secrets.

<details>
<summary>Preview the history settings</summary>

![History settings showing storage by type, protected items, and automatic cleanup controls](docs/history-en.png)

</details>

[Read the privacy notes](PRIVACY.md) for storage locations, clipboard behavior and limitations.

## Build from source

Open <code>Capyko.xcodeproj</code> in Xcode and run the **Capyko** scheme. The project uses SwiftUI, AppKit, Vision and SQLite FTS5. It has no third-party package dependencies. The beta was built with Xcode 27.3.

~~~sh
git clone https://github.com/qqtired/Capyko.git
cd Capyko
./script/build_and_run.sh --test
./script/build_and_run.sh --demo
~~~

Demo mode uses a temporary database, a private pasteboard and sample content. Run <code>./script/build_and_run.sh</code> for a regular debug build. Debug and release histories are separate.

Run <code>./script/package.sh</code> to build a universal disk image and checksum in <code>dist/</code>. The Xcode project is checked in. If you change <code>project.yml</code>, regenerate the project with [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## License

[MIT](LICENSE) · Roman (Tired) · [Russian guide](README.ru.md)
