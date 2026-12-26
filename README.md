<p align="center">
  <img src="docs/images/copycat-icon.png" width="128" height="128" alt="Copycat">
</p>

<h1 align="center">Copycat</h1>

<p align="center">
  A free clipboard manager for macOS.<br>
  Press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>V</kbd> to find and paste something you copied earlier.
</p>

<p align="center">
  <a href="#installation">Installation</a> ·
  <a href="#shortcuts">Shortcuts</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="https://github.com/KhalidSaifullahFuad/copycat/issues">Report an issue</a>
</p>

![Illustration of the Copycat mascot peeking over the clipboard shelf](docs/images/copycat-banner.png)

## Features

- **Clipboard history** — Browse text, links, images, files, colors and verification codes in a shelf at the bottom of your screen.
- **Instant search** — Type to filter by content, app or file path. You can even search for words inside screenshots.
- **Quick paste** — Press <kbd>⌘</kbd> <kbd>2</kbd> to paste the link you just copied over.
- **Pinboards** — Keep snippets, links and brand assets together by project. Pinned clips survive a history clear.
- **Paste Stack** — Copy several items in a row, then paste them in the same order.

### Screenshot

![Copycat’s shelf showing text, link, verification code and color cards](clipshelf-screenshot.png)

## Installation

Requires **macOS 14 Sonoma or later** and a **Swift 5.10+** toolchain.

```sh
git clone https://github.com/KhalidSaifullahFuad/copycat.git
cd copycat
./scripts/bundle-app.sh
open .build/ClipShelf.app
```

The app runs in the menu bar. The current build still appears as **ClipShelf**.

For direct paste and Paste Stack, choose **Allow Pasting into Apps…** from the menu bar. Enable **ClipShelf** in **System Settings → Privacy & Security → Accessibility**.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>V</kbd> | Toggle the shelf |
| <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>C</kbd> | Start or stop Paste Stack |

### While the shelf is open

| Shortcut | Action |
| --- | --- |
| <kbd>←</kbd> / <kbd>→</kbd> | Move between clips |
| <kbd>⌘</kbd> <kbd>←</kbd> / <kbd>⌘</kbd> <kbd>→</kbd> | Switch between history and pinboards |
| <kbd>⌘</kbd> <kbd>1</kbd> … <kbd>9</kbd> | Paste a numbered result |
| <kbd>Return</kbd> | Paste the selected clip |
| <kbd>⇧</kbd> <kbd>Return</kbd> | Paste as plain text when available |
| <kbd>Space</kbd> | Preview the selection when the search field is empty |
| <kbd>⌘</kbd> <kbd>Delete</kbd> | Delete a clip or remove it from a pinboard |
| <kbd>Esc</kbd> | Close the preview, clear search or dismiss the shelf |

## Privacy

Copycat stores history and pinboards locally in `~/Library/Application Support/ClipShelf/`. The app does not encrypt these files. Displaying a link card may contact the linked website to fetch a preview.

From the menu bar, you can pause capture, ignore specific apps or set history to expire after a day, a week or a month. By default, Copycat keeps the latest 1,000 clips and ignores Passwords and Keychain Access.

## FAQ

<details>
<summary><strong>How do I paste several items into a form?</strong></summary>

Press <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>C</kbd> and copy a name, email address and phone number. Click the first field, then press <kbd>⌘V</kbd> → <kbd>Tab</kbd> → <kbd>⌘V</kbd> → <kbd>Tab</kbd> → <kbd>⌘V</kbd>. Paste Stack stops after the last item.

</details>

<details>
<summary><strong>How do I save a clip permanently?</strong></summary>

Right-click the card and choose **Pin to → New Pinboard…** or select an existing board. Pinboards are exempt from history limits.

</details>

<details>
<summary><strong>Why does selecting a clip copy it without pasting?</strong></summary>

Check Accessibility access for ClipShelf. Without permission, you can still press <kbd>⌘V</kbd> to paste manually. If you rebuilt the app with ad-hoc signing, grant access again.

</details>

<details>
<summary><strong>How do I run the built-in checks?</strong></summary>

From the repository root, run `swift run ClipShelf --self-test`.

</details>
