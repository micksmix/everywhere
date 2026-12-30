# Everywhere

Instant file and folder search, built for macOS. Find files as you type, narrow the
results, and preview or open what you need. Everywhere indexes **filenames and
metadata—not file contents**.

**macOS 13+ · Apple Silicon and Intel**

![Everywhere in light mode: report ext:pdf finds PDF reports, with matching names highlighted and results sorted by modification date](<docs/search-light.png>)

*Find a report by name and extension. Native app captures use an illustrative sample index.*

## Install

[Download the latest release](https://github.com/micksmix/everywhere/releases/latest),
unzip it, and drag Everywhere to Applications. Or install it with:

```sh
curl -fsSL https://raw.githubusercontent.com/micksmix/everywhere/main/Scripts/install.sh | sh
```

### Homebrew

```sh
brew tap micksmix/tap
brew trust micksmix/tap
brew install --cask micksmix/tap/everywhere
```

Update through **Everywhere → Check for Updates…** or Homebrew.
The app is signed ad hoc and is not notarized. If macOS blocks the first launch,
allow it in **System Settings → Privacy & Security → Open Anyway**.
macOS may ask for file access again after an update to an ad-hoc build.

## Your first search

1. Launch Everywhere. If the **Allow Full Disk Access** guide appears, follow
   it or choose **Continue with Limited Access**.
2. Choose **Home folder**, **Entire Mac**, or specific folders to index. You can
   reopen the access guide with **Settings → File Access → Set Up Full Disk
   Access…**. If you've already indexed, use **Reindex Accessible Files** after
   granting access and reopening Everywhere.
3. Type a filename fragment. **Return** selects the first result; **↑/↓** moves
   through results. Press **Return** again to open, or **Space** for Quick Look.

For faster searches as you type, leave **Settings → Search Performance →
Keep filename index in memory** on. [Learn how the cache works](docs/USER_GUIDE.md#search-memory-and-database-format).

**Should I enable Spotlight refresh?** For most people, leave **Live Updates** on
and Spotlight refresh off. If macOS Spotlight finds new files before Everywhere
does, or you keep Live Updates off, try **Settings → Indexing → Refresh filename
matches with Spotlight**. It checks matching files on disk after you pause typing
and saves any updates to Everywhere's index. The extra checks won't speed up
searches. [When to use it and how it works](docs/USER_GUIDE.md#refresh-filename-matches-with-spotlight).

Bring the window back with the menu bar icon or **⌥Space** while Everywhere is
running. The shortcut is customizable, and launch at login is optional.

### A few searches to try

| Search | Finds |
| --- | --- |
| `report ext:pdf` | PDF files with “report” in the name |
| `type:image size:>10MB` | Images larger than 10 MB |
| `in:~/Documents dm:pastweek` | Items in Documents modified in the past week |

Click **?** beside the search field for tips, or read the
[search guide](<docs/USER_GUIDE.md#find-a-file-or-folder>).

### Build a search visually

**Search** is the default. Choose [**Structured Search**](docs/USER_GUIDE.md#structured-search)
to combine criteria without typing a query. Try **Name → Contains → report**, click
**+**, then choose **Kind → Is → PDF**. Choose **Match any** to find items that
meet either rule. Switch back to **Search** to return to your typed query.

This version rebuilds older indexes once for creation dates and file attributes.
Finder tags and last-opened dates are optional in **Settings → Indexing** and
can make indexing slower.

## Built for your workflow

- **Search your way.** Filename fragments, wildcards, regex, boolean queries, and
  path matching, plus filters for type, size, date, and folder.
- **Keep projects in reach.** Save named folder sets and search expressions as
  scopes, then pin favorites or choose a default. Switching scopes filters the
  index without starting a scan.
- **Do more from the results.** Sort and resize columns, scroll wide results,
  shorten displayed paths with folder aliases, preview with Quick Look, open in
  another app or Terminal, reveal in Finder, and copy files, names, or paths. Drag files or folders
  into Finder or attach them to a message. Select one or more files and press
  **⌘Delete** or right-click → **Move to Trash…**. Everywhere always asks for confirmation.
- **Find files on disconnected drives.** Retain the last indexed metadata for
  removable and network volumes. Reconnect the drive to open or preview a file.
- **Control the background work.** Choose folders and exclusions, pause or resume
  scans, and search the saved index immediately. Live updates, startup catch-up,
  and optional scheduled checks keep supported locations current. The search window
  shows indexing progress and reports rebuild or monitoring problems.

![Everywhere in dark mode: a pinned Photos scope and the native context menu with Open, Show in Finder, Quick Look, and copy actions](<docs/file-actions-dark.png>)

*Right-click a result for native file actions. With results focused, **⌘C** copies
files for Finder Paste; **⇧⌘C** copies their paths.*

## Build from source

Requires Swift 5.9+, Apple's macOS build tools, Python 3, and
[Pandoc](https://pandoc.org/installing.html) (`brew install pandoc`).

```sh
make test
make app
open .build/Everywhere.app
```

Use `make install` to build and copy the app to `/Applications`.
For contributors, `make test-performance` runs the search/indexing regression tests
in release mode. See [performance coverage and limitations](<docs/SEARCH_PERFORMANCE.md#performance-regression-coverage--november-5-2026>).

## Documentation

- [User guide](<docs/USER_GUIDE.md>): setup, search syntax, shortcuts, and troubleshooting. Also available offline from the app's Help menu.
- [Changelog](<CHANGELOG.md>): release changes.
- [Search performance](<docs/SEARCH_PERFORMANCE.md>) and [live-update performance](<docs/MONITORING_PERFORMANCE.md>): measurements, safeguards, and limitations.
- [Contributor guide](<AGENTS.md>): architecture and development workflows.
- [Release guide](<docs/RELEASING.md>) and [website guide](<docs/WEBSITE.md>): building and publishing.

## Credits and license

Inspired by [Everything](https://www.voidtools.com/) and
[FSearch](https://github.com/cboxdoerfer/fsearch); independently implemented for macOS.
Licensed under [Apache 2.0](<LICENSE>).
