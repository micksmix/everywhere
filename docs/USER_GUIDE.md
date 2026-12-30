# Everywhere user guide

[Project overview and installation](../README.md)

The Homebrew release includes native Apple Silicon (ARM64) and Intel (x86_64)
binaries in one app for macOS 13 or later. Maintainers can find the automated
build and tap setup in [Release guide](RELEASING.md).

Click **?** at the right of the search row for syntax tips. Click outside the tips or
press **Escape** to dismiss them without changing your query. Choose **Full Search Guide**
in the tips, or **Help → Search Syntax**, to open the syntax reference directly.

Choose **Help → Everywhere Help** or press **⌘?** to open this guide in the resizable Everywhere Help window.
Use **Find on Page** to search the current help page; press Return to advance to the next match.
The Back, Forward, and User Guide toolbar buttons navigate help pages.
The installed app includes offline help, installation information, performance notes,
and the Apache License 2.0 text. Quick tips work offline too. When running with
`make run`, full Help opens the corresponding online guide section.
Choose **Everywhere → About Everywhere** for license information and the
[project website](https://github.com/micksmix/everywhere).

## Common tasks

- [Open or return to Everywhere](#open-or-return-to-everywhere)
- [Find a file or folder](#find-a-file-or-folder)
- [Structured Search](#structured-search)
- [Shorten paths with aliases](#shorten-paths-with-aliases)
- [Use search modifiers](#use-search-modifiers)
- [Search with patterns](#search-with-patterns)
- [Filter by type, size, date, or folder](#filter-by-type-size-date-or-folder)
- [Save and switch search scopes](#save-and-switch-search-scopes)
- [Search disconnected volumes](#search-disconnected-volumes)
- [Preview results and revisit searches](#preview-results-and-revisit-searches)
- [Open, reveal, or copy results](#open-reveal-or-copy-results)
- [Choose indexed folders](#choose-indexed-folders)
- [Exclude names](#exclude-names)
- [Pause and resume indexing](#pause-and-resume-indexing)
- [Manage live updates and startup checks](#manage-live-updates-and-startup-checks)
- [Refresh filename matches with Spotlight](#refresh-filename-matches-with-spotlight)
- [Rebuild the index](#rebuild-the-index)
- [Troubleshoot missing results or shortcuts](#troubleshoot-missing-results-or-shortcuts)
- [Keyboard shortcuts](#keyboard-shortcuts)

## Open or return to Everywhere

Launch Everywhere from Applications, or from the app bundle you built.
Everywhere stays in the menu bar when all its windows are closed. While a search or
Settings window is open, it appears in the Dock and **⌘Tab** app switcher, and its
normal menus appear at the top of the screen when Everywhere is active. Closing the
last window removes the Dock and app-switcher entries.
While the app is running, click its menu-bar icon to open or restore the search window.
Click the icon again while the window is visible to minimize back to the menu bar:
the search window closes, the app hides, and no minimized window is added to the Dock.
Everywhere keeps running and updating the index. Clicking when the app is hidden,
the window is minimized, or the window is closed brings it back.
The global shortcut (default: **⌥Space**) and right-click menu's **Open Everywhere**
always bring the window forward rather than minimizing it.

Closing the window keeps the app running. To quit, use **⌘Q** or right-click the
menu-bar icon and choose **Quit Everywhere**. The shortcut works only while the app is running.
By default, quitting first asks whether to quit or minimize instead; choose **Minimize**
to close the window and keep Everywhere in the menu bar. Enable
**Settings → General → Quitting → Always quit without asking** to quit immediately.

To start automatically when you log in to your Mac, open the installed app and enable
**Settings → General → Startup → Launch on Startup**. You can open **Settings…** by
right-clicking the menu-bar icon. If approval is needed, click **Open Login Items…**
and allow Everywhere in macOS System Settings. Turn the toggle off to stop launching
at login. The toggle refreshes when you return from System Settings. This option is
unavailable when running the unbundled executable with `make run`.

Open **Everywhere → Settings… → Shortcuts** to toggle **Enable global shortcut** or change
the shortcut. Click **Record Shortcut**, then press and release the combination you want.
Letters, numbers, punctuation, navigation keys, and function keys are supported. Include
Control, Option, or Command unless using a function key; Shift alone is not enough.
The captured combination is displayed using your keyboard layout and saved across launches.
Use **Clear** to remove it or **Reset to ⌥ Space** to restore the default.

Escape cancels recording. Switching away from the window also cancels; the global
shortcut is temporarily suspended while recording. Known system and app-menu conflicts
are reported before saving, and registration failures appear in Settings with a retry
option. macOS cannot expose every other app's shortcuts, so some conflicts cannot be
identified in advance.

## Find a file or folder

1. Press **⌘F** to focus the search field.
2. Type a name, such as `report`. Searching starts immediately as you type.
3. Choose **All**, **Folders**, or **Files** beside the search controls.
4. Click a result column heading to sort the search results; click again to reverse the order. The column and direction are saved across launches.
5. Drag a column heading’s edge to resize the column. Scroll sideways when columns extend past the window. The app saves the column layout. Long values stay on one line and are truncated in the middle until the column is wide enough.

The **Path** column sorts complete paths, ignoring case. The ordering applies to all
matches before pages load, so scrolling continues the same order.

Simple name searches match literal fragments anywhere in a name: `port` finds
`report.pdf`, and `.pas` finds names containing `.pas`, including the dot.

The table loads 200 results initially and adds pages as you scroll. The status bar shows
loaded rows, the full match count, and request-to-publication time (excluding table drawing).
While a slow search is running, the status bar shows **Searching…** in place of the previous
counts. **No Matches** appears after a search finishes. If an empty result is limited
to a saved scope, click **Search All Locations** to repeat the query across the
index with your other search options. On opening, the empty-search view shows
recently modified items, newest first,
with the **Date Modified** sort arrow. Click any column heading to sort all indexed
items by that column. Click **Size** once for the smallest items or twice for
the largest. Items with the same size stay in ascending name order either way.
Sorting respects the kind and hidden-file filters and applies across all pages.
Clearing a query with **×**, or pressing
**⌘K** even when the field is empty, restores recent items. Your saved sort column and
direction are used for typed searches; opening the app starts with recent items.

Everywhere searches names and paths, not the text inside documents.

## Structured Search

Choose **Structured Search** above the results or use **Search → Structured Search**.
In narrow windows, the magnifying glass selects **Search** and the list icon selects
**Structured Search**. Everywhere opens in **Search**. You can switch back and
forth during a session without losing your typed query or your criteria.
Both modes use the selected search scope and the same results table.

To find large PDF reports from the past week, keep **Match all** selected.

1. Choose **Name → Contains** and enter `report`.
2. Click **+** and choose **Kind → Is → PDF**.
3. Click **+** again and choose **File Size → Is Greater Than**. Enter `5M`.
4. Add **Last Modified Date → Is Within the Last**, enter `7`, and choose **days**.

Results update as you edit. Click **?** on a row for input tips, **−** to remove a
criterion, or **Clear** (**⌘K**) to reset the builder and its options. Empty text
fields are ignored. Press **⌘F** to focus the first text field and **Return** from
a text field to select the first result.

**Match all** requires every criterion in a group. **Match any** accepts any one
criterion. Click **Add Group** to combine groups. For example, create one group
for PDF reports and a second for images whose names begin with `scan`. Use
**Match all** within each group and **Any group** above them to see both sets.
Choose **All groups** when every group must match.

### Choose criteria

| Attribute | How to use it |
| --- | --- |
| Name | **Contains** requires all space-separated fragments in any order. **Contains Phrase** keeps spaces together. **Contains Words** matches whole words. **Doesn’t Contain** excludes any listed fragment. |
| Path | Match the full path including the filename, for example **Begins With** and `/Users/Lee/Documents/`. Display aliases have no effect. |
| Folder Names | Match any one enclosing folder. **Is** and `Docs` match files anywhere below a folder named Docs. |
| Tag | Match a Finder tag. **Is** and `In progress` match that complete tag. |
| Extension | Enter `pdf` or `.pdf`. For multiple extensions use **Is Any Of** or **Is None Of** with `pdf, txt`. **Is Present** and **Is Missing** need no value. Extension rules apply to files. |
| Kind | Choose a category or exclude it with **Is Not**. Categories use extensions and indexed file attributes. **Directory** includes packages, **Folder** excludes them, and **Package (Bundle)** selects them. |
| File Size | Enter bytes or decimal units K, M, G, T, such as `1.5G`. KiB, MiB, GiB and TiB use powers of 1024. |
| Last Modified Date, Created Date, Last Opened Date | Pick a day, today, yesterday, or a rolling interval in minutes through years. Absolute comparisons include the whole selected day in your local time zone. |

For text attributes, separate **Any Of** values with commas or semicolons.
**Matches Pattern** applies to the entire value, with `*` for any number of
characters and `?` for one. The two RegEx operators accept regular expressions.
Other text operators treat characters such as `!`, `|` and `*` literally.

**Tag** and **Last Opened Date** require **Settings → Indexing → Index Finder tags
and last opened dates**. This is off by default. Changing it rebuilds the index.
Reading this metadata for each item can slow scans considerably, especially on
network drives. Results use the most recently indexed values. macOS may have no
last-opened date for an item. Items with unavailable metadata, including symlinks,
cannot match those criteria.

### Options for all groups

Click **Options** to adjust the whole structured search.

- **Case Sensitive** distinguishes `a` from `A`. **Diacritics Sensitive**
  distinguishes `n` from `ñ`. By default, case is ignored and accents matter.
- **Invisible Items**, **Package Contents**, and **Trashed Contents** can each
  be included, excluded, or shown exclusively. Invisible items include dot names,
  items marked hidden, and their descendants. Package contents are the items
  inside a bundle. Trash searches cover indexed items under `.Trash` and
  `.Trashes`. Built-in exclusions skip common Trash locations by default.
  [Review exclusions](#exclude-specific-folders-and-name-patterns) and rebuild
  if you want to include those locations.
- **Limit Folder Depth** counts levels below a scope's selected folders, or
  below each indexed root without a folder scope. Enter `0` for direct children
  or `1` to include one more level.
- **Limit Amount** caps the results in the selected sort order. Leave either
  limit blank for no limit.
- **Calculate Folder Sizes** adds up the sizes of all indexed files below each
  folder, including files that do not match the other criteria. The total appears
  in the Size column and applies to size comparisons and sorting. Excluded and
  unindexed files are absent from the total. Checking depth and calculating
  folder sizes can take longer on large indexes.

## Shorten paths with aliases

1. Open **Settings → Path Aliases** and click **Add Alias…**.
2. Enter an absolute **Folder Path** or click **Choose Folder…**. Enter an **Alias** and click **Save**.

Mapping `/Volumes/personal_folder/SalMBBS/` to `sh:user_configured` displays
`sh:user_configured/Notes/report.pdf` for the corresponding file. If several aliases
match, the most specific folder wins. Hover over a result to see its full path.
Search, sorting, and file actions such as **Open**, **Show in Finder**, and **Copy Path**
use the full path. Changes appear immediately without reindexing.

## Use search modifiers

These buttons are beside the search field in the row above the results. Click to switch an option on or off;
the Search menu controls the same options.

| Button | Effect |
| --- | --- |
| **Aa** | Match case: distinguish `Report` from `report` |
| **Word** | Match whole words in ordinary text searches instead of word prefixes or partial words |
| **Path** | Match against the full path, including containing folders |
| **.\*** | Interpret the entire query as a regular expression |
| **Hidden** | Include names beginning with a dot, such as `.gitignore` |

Case, whole-word, path, and regex matching start off disabled. Hidden names start off
included. The Hidden control filters the item's own name; it does not promise to hide
every descendant of a hidden folder.

For example, turn on **Path** and search for `Invoices` to match files whose paths
contain that folder name. If a search behaves unexpectedly, check the active modifiers.

## Search with patterns

Keep **.\*** off for the ordinary query examples below.

| Query | Use |
| --- | --- |
| `report` | Find the fragment `report` anywhere in a filename |
| `annual report` | Require both terms |
| `"annual report"` | Keep words together as one phrase term |
| `report \| invoice` | Match either group of terms |
| `report !draft` | Match `report` and exclude `draft` |
| `*.pdf` | Match filenames ending in `.pdf` |
| `*budget*` | Find `budget` anywhere in a filename |
| `photo-??.jpg` | Match exactly two characters between `photo-` and `.jpg` |
| `/Users/alex/Documents/` | Find paths under that absolute directory; replace it with your own path |

`*` matches zero or more characters; `?` matches one character. Wildcard patterns
match the entire target, so include surrounding stars when searching for a fragment.
With **Path** enabled, the target is the entire path rather than just the name.
A term containing `/` also uses path matching even when the Path button is off.
A trailing slash on a non-wildcard path term means a path-prefix search. Use `in:`
or `parent:` to select a folder scope explicitly.

Whitespace combines terms with AND, and `|` separates alternative groups. Parentheses
are not a grouping feature of the ordinary query language. Plain name queries use literal
substring matching. Add wildcards or enable Word to express a more specific match.

### Regular expressions

1. Turn on **.\***.
2. Enter a regular expression, for example `^report-\d{4}\.pdf$`.
3. Turn on **Aa** for case-sensitive matching, or **Path** to apply the expression to full paths.
4. Turn **.\*** off before returning to ordinary queries.

That example matches names such as `report-2026.pdf`. In regex mode, `^` and `$` anchor
the start and end, `\d{4}` matches four digits, and `\.` means a literal dot.
Ordinary wildcard syntax such as `*.pdf` is not a valid substitute for a regex.
The Word button does not add boundaries to a regex; express those in the pattern itself.
An invalid expression shows an error in the results area. Edit the expression or
click **Turn Off Regex** to run the same text as a normal search.

## Filter by type, size, date, or folder

Keep **.\*** off when using filters. Filters combine with ordinary name terms,
phrases, wildcards, `!`, and `|`. Terms within a group are ANDed; `|` separates
alternative groups, so `ext:pdf report | ext:txt notes` matches either complete group.
The existing All/Files/Folders and Hidden controls still apply to every group.

| Query | Meaning |
| --- | --- |
| `ext:pdf;txt report` | PDF or text files whose names contain report |
| `type:image vacation` | Image files whose names contain vacation |
| `file: !ext:zip` | Files other than ZIP files |
| `folder:Projects` | Folders whose names contain Projects |
| `size:>100MB` | Files larger than 100 decimal megabytes |
| `size:1MiB..10MiB` | Files from 1 through 10 binary mebibytes, inclusive |
| `size:empty` | Zero-byte files |
| `dm:pastweek` | Items modified within the previous week |
| `dm:2025-01-01..2025-01-31` | Items modified during January 2025 |
| `in:~/Documents report` | Matching descendants of Documents |
| `parent:"~/My Documents"` | Direct children of My Documents |
| `ext:pdf !in:~/Downloads` | PDF files outside Downloads |
| `"ext:pdf"` | The literal filename text ext:pdf |

`ext:` ignores case and applies only to files. `type:` supports `image`, `audio`,
`video`, `doc`, `code`, `archive`, `spreadsheet`, `presentation`, and `pdf`; these
are extension-based categories, not content inspection. Size filters also apply
only to files; directory sizes are not summed.

Sizes accept `>`, `>=`, `<`, `<=`, `=`, `!=`, and `minimum..maximum` ranges.
Units `KB`, `MB`, `GB`, and `TB` are decimal; `KiB`, `MiB`, `GiB`, and `TiB`
are binary. No unit means bytes. A range may omit either endpoint.

`dm:` (also `datemodified:`) accepts `YYYY-MM-DD`, comparisons, ranges, `today`,
`yesterday`, `thisweek`, `lastweek`, `thismonth`, `lastmonth`, `thisyear`,
`lastyear`, `pastweek`, `pastmonth`, and `pastyear`. Calendar periods use your
local calendar and time zone. A date alone covers that entire day. `<=date`
includes that day, while `>date` starts the following day. Date-range endpoints
include the entire named days. The `past…` forms end at the time of the search.
These filters use indexed modification times; rerun the query to refresh a relative
period after time passes.

`in:` (also `infolder:`) includes descendants but excludes the scope folder itself.
`parent:` includes direct children only. Folder paths must be absolute or start
with `~/`; quote paths containing spaces. Match Case applies to folder lookup.
The existing `/absolute/folder/` prefix form also benefits from tree-based lookup.
Filters search only indexed entries and do not scan additional locations.
Malformed recognized filters display an error in the results area. Quote a whole token
to search for literal text that resembles a filter, such as `"ext:pdf"`. Use
`!"ext:pdf"` to exclude that literal text. For a negated kind filter, write `!folder:`
or `!file:` as a separate term.

The supported filters are the ones listed here. Creation-date, Finder-tag, and file-content
filters, fuzzy matching, and parenthesized boolean grouping are not supported.
Unrecognized `name:value` tokens are treated as ordinary search text.

## Save and switch search scopes

Use the **All** dropdown immediately beside the search field to choose a scope.
**All** searches every indexed location. A scope limits results without changing
your typed query, search modifiers, or the index itself. Switching scopes filters
the saved index only: it does not scan folders, contact network volumes, or start
re-indexing. With the filename cache enabled, scoped name searches use the same
cache as **All**.

1. Open **Settings → Search Scopes** and click **New Scope…**.
2. Give it a unique name. Optionally add one or more indexed locations using
   **Add Indexed Location**, **Choose…**, or an absolute/`~/` path. All descendants
   of any selected folder are eligible; a similarly named sibling is not.
3. Optionally enter a saved search expression. For example, **Recent PDFs** can use
   `ext:pdf dm:pastmonth`, **Large Videos** can use `ext:mkv;mp4 size:>1GB`, and
   **Code Projects** can use `ext:py;js;ts;go`.
4. Pin frequent scopes to put them first in the dropdown. Click **Save**.
5. Choose a default for the next app launch under **Default Scope**.

Location restrictions and the saved expression are both required. Multiple locations
are combined as OR; the saved expression is ANDed with your typed query, preserving
OR branches on either side. For example, typing `invoice` in **Recent PDFs** finds
only matching recent PDFs. In Regex mode, only the typed text is a regex; the saved
expression still uses normal search syntax. Empty search text lists recent items
within the scope; clicking a result heading applies your chosen sort instead.

Use **Edit…** to rename or change a scope, or its minus button to delete it. Deleting
the selected scope falls back to **All**. Adding a folder to a scope does not index
it: select it under **Index Locations** first. Offline retained entries remain eligible.
Saved expressions support the same syntax as normal searches, not Finder tags,
`modified:<30d`, `AND`/`OR` words, or parenthesized groups. Use `dm:pastmonth`, spaces
for AND, `|` for OR, or semicolon-separated extensions instead. A `scope:` query
operator is not provided; use the dropdown.

## Preview results and revisit searches

Matching query text appears in **bold** in name/path cells. Negative terms and
filter arguments are not highlighted. Regex searches highlight matched spans.

Select one or more results and press **Space** or **⌘Y**, or choose **Quick Look**
from the context menu or Search menu. Press **Space** or **Escape** to close the
preview. Up/Down in the preview follows the results selection.

Press **Return** in the search field to focus the results and select the first match
without opening it. Use **↑/↓** to navigate, then press **Return** again to open the
selected item. If the search is still running, selection waits for its results.
With no matches, Return does not open anything. **⌘F** returns to the search field.

In the search field, press **↑** to browse older searches and **↓** to return toward
newer ones. Moving down past the newest entry restores your unfinished draft.
Up to 50 distinct queries are saved when you press Enter, open/reveal results, or
leave the field. History persists across launches. Use **Search → Clear Search
History** to delete it.

## Open, reveal, or copy results

Select one or more rows with the usual macOS selection gestures: **⌘-click** for
individual rows or **Shift-click** for a range.

| Task | Action |
| --- | --- |
| Open with the default app | Double-click, press **Return** in results, or use **⌘O** |
| Preview without opening the file | **Space** in results, **⌘Y**, or right-click → **Quick Look** |
| Show Finder’s Info window | **⌘I**, or right-click → **Get Info** |
| Reveal in Finder | **⌘R**, or right-click → **Show in Finder** |
| Choose another app | Right-click a single result → **Open With** |
| Open a directory in Terminal | **⌥⌘T**, or right-click → **Open in Terminal** |
| Copy files for pasting into Finder | **⌘C** with results focused, or right-click → **Copy File** / **Copy Files** |
| Copy to a Finder folder or attach to a message | Drag a result or a selection onto the destination |
| Copy the full path | **⇧⌘C** with results focused, or right-click → **Copy Path** |
| Copy just the filename | Right-click → **Copy Name** |
| Move one or more files to the Trash | **⌘Delete** with results focused, or right-click → **Move to Trash…** |

Open in Terminal uses Terminal.app by default. In **Settings → Terminal**,
click **Choose Application…** to select another terminal. The choice is saved and applies
immediately. **Use Default** restores Terminal.app. The selected application must support
opening folder URLs. Launch errors are shown in an alert.

By default, opening asks for confirmation first: double-clicking a result, pressing
Return in the results list, using **⌘O**, or choosing **Open** in the context menu shows a sheet with
**Open** and **Cancel** buttons. Check **Don’t Ask Again** to open immediately from now
on; the same choice is available as **Settings → General → Opening Files → Ask before
opening files**, where you can turn the confirmation back on.

**Move to Trash…** always asks for confirmation, even if you turned off the prompt
for opening files. Right-click a selected file to act on the whole selection.
Right-click an unselected file to act on that file alone. Review the full paths,
then choose **Move to Trash** or **Cancel**. The shortcut requires a selection.
Folders, offline items, and files already in the Trash are excluded from this action.
Select only available files to enable it.

If a file can’t be moved, Everywhere lists it and the reason. To restore a file,
open the Trash in Finder and drag the file back to its folder.

File copying writes separate native file URLs, including for multiple selections; it
requires an explicit selection and available locations. **⌘C** while editing the search
field still copies selected text. Copied names or paths from multiple selections are
separated by newlines. For a file, Open in Terminal uses its containing directory. Open actions handle up to ten items at
once; Open in Terminal handles up to five. With no explicit selection, keyboard open
and reveal actions use the first result. **Get Info** opens Finder’s own information
windows for up to ten selected files or folders, or the first result if nothing is
selected. It is also available in the **Search** menu and leaves your clipboard unchanged.

## Choose indexed folders

1. Open **Everywhere → Settings…** with **⌘,**.
2. Select **Index Locations** in the Settings sidebar, then click **Browse…**, choose folders, and confirm.
   Alternatively, enter a path in **Add a folder to index…** and click **Add**.
   `~` expands to your home directory when using the text field.
3. Remove unwanted locations with the minus button.
4. Choose **Rebuild Index** under **Indexing → Maintenance** once the current operation is finished.

On first launch, choose **Home folder** (recommended), **Entire Mac**, or **Choose folders**,
then click **Start Indexing**. No scan begins before this choice. Home includes `~/Library`.
Entire Mac indexes accessible files under `/`. Existing installations keep their locations.
An empty saved location list stays empty; add a folder to resume indexing files.

We recommend **Full Disk Access** for more complete results and fewer permission prompts,
even when indexing only Home. Everywhere indexes filenames and metadata, not file contents.
Everywhere checks access at launch, including when you have a saved index. If macOS
denies access during initial setup or when indexing locations that include protected folders,
the **Allow Full Disk Access** guide appears before indexing starts. Choose **Continue with
Limited Access** to remember that choice. Once Everywhere detects access, the guide stays
closed unless it detects access has been lost on a later launch.

You can reopen the guide from **Settings → File Access → Set Up Full Disk Access…**.
Click **Open Full Disk Access Settings** to open **System Settings → Privacy & Security →
Full Disk Access**. If Everywhere is missing, drag the app icon from the guide into the
list, or click **+** and add Everywhere from Applications. Turn on Everywhere, and quit
and reopen it if macOS asks. The launch guide checks access when you return from System
Settings. You can also click **Check Again**.
If you already scanned, choose **Reindex Accessible Files** in **Settings → File Access**
when the current operation finishes. Started from a terminal, it is the terminal that needs
the access instead. Without access, you can still search accessible files,
but protected files may be missing. Access remains
subject to macOS permissions, mounted volumes, and index exclusions.

Without Full Disk Access, macOS asks once each for Desktop, Documents, Downloads, and
Photos access, and once for **data from other apps** when the scan reads other
applications' library containers. macOS may ask again after an update to an ad-hoc signed
build. For the same build, a past **Don't Allow** sticks. To be asked again with Everywhere's
explanation, quit Everywhere and reset the stale decision, for example
`tccutil reset SystemPolicyDownloadsFolder app.everywhere.macos` (similarly for
`SystemPolicyDesktopFolder`, `SystemPolicyDocumentsFolder`, and `Photos`). Full Disk
Access removes all of these prompts, including the other-apps one, which has no
explanation string.

When a scan finishes with items macOS kept unreadable while access is still denied, a
notice below the results shows the skipped count and offers **Set Up Full Disk Access…**.
Dismissing it hides the notice for the rest of the session.

Live updates and periodic reconciliations keep the index current, so a manual rebuild is
rarely needed. To clear accumulated drift, Everywhere recommends a full rebuild once the
last one is more than 30 days old: a notice below the results offers **Rebuild Index**,
and a successful rebuild resets the recommendation. Dismissing the notice hides it for
the session. You can also start a rebuild from **Settings → Indexing → Maintenance**,
the Search menu, or the menu-bar icon.

macOS has no public Full Disk Access status API. Everywhere uses a read-only access probe
without reading file contents. Missing probe files and ordinary filesystem permission
errors are inconclusive and do not trigger the launch dialog. You can always open the
access settings manually from **Settings → File Access**.

## Search disconnected volumes

In **Settings → Index Locations**, each configured location shows its availability
and automatic **Local Disk**, **Network Disk**, or **Removable Disk** classification.
Use **Storage type** to override the classification if automatic detection is unsuitable. Each location has a **Keep index
when unavailable** option, enabled by default. A retained index stays searchable
when a disk is unplugged or a share is offline, including through saved scopes.

Offline rows are marked **(Offline)** and show their last indexed name, size, date,
and path. **Copy Name** and **Copy Path** still work, including **⇧⌘C** in results.
Dragging includes only items from available locations.
Copy Files, Move to Trash, opening, revealing, Get Info, Terminal, Open With, and previews wait until
the location is available again, avoiding
filesystem calls that could block on a disconnected share.

Availability is checked about every five seconds while the service is running, even
with Live Updates off. Reconnecting a known volume reuses its existing entries and
reconciles changes instead of clearing the whole index. Stable volume UUIDs and share
identities also recognize moved mount points; old paths are relocated only after the
same volume is identified. Folders selected in saved scopes follow identified mount
moves; paths typed inside a search expression remain literal and may need editing.
A different disk mounted at the same path does not inherit
the old disk's cached results as if they were current. Where stable identity cannot
be established, Everywhere falls back conservatively rather than assuming a match.

Turning retention off removes that location's cached subtree once it is unavailable;
a later reconnect must index it again. A rebuild preserves retained offline subtrees
while refreshing available locations. With indexing disabled, availability still updates
but no automatic scans or index removals run. Network filesystems without usable
FSEvents refresh on reconnection, manual rebuild, or configured full checks; they do
not get continuous file-level updates. Existing journal checkpoints receive one full
reconciliation after this upgrade to establish the location-identity baseline.

## Exclude names

1. Open **Settings… → Custom Exclusions → Names Containing**.
2. Enter text such as `node_modules` or `cache` and click **Add**.
3. Rebuild the index to apply the change to the existing results.

Exclusions are case-insensitive name fragments, not glob patterns. `cache` can exclude
both `cache` and `ImageCache`; `*.tmp` is not interpreted as a wildcard exclusion.
Excluding a directory also prevents its contents from being indexed during a rebuild.
Remove an exclusion with its minus button, then rebuild to include those items again.

## Pause and resume indexing

Files appear automatically as indexing progresses, even with the search field empty.
You can search immediately; results refresh as more files become available.

When a saved index contains entries, the status bar shows **Indexing in 0:02:00** by default. Search the saved index
while you wait. The button beside it reads **Resume** and starts indexing immediately, skipping the remaining delay.
To hold the countdown instead, choose **Pause Indexing** in the Search menu; the title then shows the frozen remaining
time as paused, and **Resume** starts indexing. Closing and reopening the window does not restart the timer.
Quitting and relaunching starts a new countdown.

In **Settings → Indexing**, enter a startup delay and choose **Seconds**, **Minutes**, or
**Hours**. Zero starts immediately; the maximum delay is 365 days. Editing the delay during
a countdown resets its remaining time to the new value, preserving pause for a nonzero delay.
**Rebuild Index** bypasses the delay.

Turn off **Enable indexing** to stop scans, catch-up, and live updates. The setting persists
across launches, and saved results stay searchable (but may be stale). An in-flight filesystem
operation or final search preparation may finish before stopping. Re-enable indexing to start
a fresh countdown and catch up on changes. Empty indexes start building immediately when indexing is enabled.

While a scan is running, the status bar shows a small spinner, an item count, and **Pause**.
Click **Pause**, then **Resume** to continue from the same point. These controls are also
available in Settings and the Search menu.

Pausing is cooperative: the current filesystem operation may take a moment to finish.
The spinner becomes a static pause icon. Counts and folder/skipped details are available
by hovering over the indexing status.

Resume preserves work only while the app stays open. Quitting does not save the active
walk for later resumption. The final **Preparing search…** step cannot pause.
The spinner indicates activity, not a percentage or an estimated finish time.

## Manage live updates and startup checks

Use the **Live Updates** switch in the window's bottom status bar to toggle monitoring.
The switch shows your saved on/off choice immediately, including during startup or a
paused scan. The separate green **Live** dot indicates that monitoring is running; an
on switch with **Live updates inactive** means monitoring has not started or is unavailable.
The switch is unavailable while indexing is disabled. The same control is available in
**Settings… → Indexing → Live Updates → Watch the file system for changes**.
Turn it on to keep the index up to date while Everywhere runs. Turn it off to stop ongoing
monitoring after any current scan and startup catch-up finish. This setting is separate
from pausing an active scan and does not cancel or resume that scan or bypass a startup delay.

Monitoring uses macOS file-system notifications rather than repeatedly walking your folders.
Indexing continues when the search window is closed, minimized or completely
covered. Everywhere waits until you can see the window again to refresh the list
for accumulated changes and resume background search preparation.
Full scans use at most two directory workers, leaving more CPU
available for other apps. Large first scans can still take time; pause them if needed.
Ordinary file edits check the changed file directly, without listing every sibling.
Creates, deletes, and renames share a parent-folder check, preserving the actual filename
spelling even for case-only renames. Unchanged metadata does not rewrite index entries
or refresh search results; content edits with unchanged indexed metadata need no update.

Changes are batched: during large builds or sync activity, the batching interval grows
from half a second to at most eight seconds. Recently checked paths can wait briefly for
a follow-up check. Continuous activity cannot postpone a batch indefinitely, but results
may lag several seconds under churn; ordinary edits usually appear within about a second.
Very large bursts can trigger broader recovery checks rather than an unbounded queue.
New or replaced folders and unreliable event history can also require recursive checks.
If a folder is replaced by a file or symbolic link, its former contents disappear from
results without following the replacement link.

At startup, Everywhere catches up on changes recorded while it was closed. A valid saved
checkpoint lets it reconcile recorded file and folder changes instead of walking every file again.
Each indexed volume has its own saved position in its event history. Connecting or
disconnecting an unrelated volume does not force a full check. Mounted volumes inside
an indexed location are included unless excluded. With live updates enabled, Everywhere
checks for changes to these volumes within about a minute and restarts monitoring as needed.
Saved positions stay before edits in folders waiting for a follow-up check, including
when more edits arrive before the check. A failed checkpoint write preserves pending
work for replay. Startup catch-up finishes after every indexed volume has been checked.

A full check can still occur when:

- This is the first run, or there is no usable checkpoint.
- Index locations, exclusions, or other index configuration have changed.
- An indexed volume's journal identity has changed, or its event history cannot be trusted.
- An indexed volume does not provide persistent event history.
- The last full-scan baseline is at least seven days old when the app starts.
- You explicitly rebuild the index.
- An optional scheduled full check is due.

The seven-day rule is checked at launch; it is not a scheduled weekly background job.
An upgrade from a version without per-volume checkpoints needs one full check to establish its baseline.

If a full scan fails, Everywhere shows the error instead of repeatedly restarting the same
scan on availability polls or scheduled checks. After fixing the cause, choose **Rebuild Index**
or turn indexing off and on to retry. A detected change to an indexed location can also
start a new check. Failed live-update batches keep their pending work for retry without
forcing a new whole-index baseline. A recovery batch that already requires a recursive
check can repeat that check until its error is fixed.

### Refresh filename matches with Spotlight

**Leave this off if Live Updates keeps your results current.** Spotlight refresh
adds a background lookup and disk checks to eligible searches. It can help during
a burst of changes, but some lookups use considerable CPU even when they find
nothing. [Compare speed and freshness with Spotlight on and off](SEARCH_PERFORMANCE.md#spotlight-on-versus-off-december-2026).
This switch affects Everywhere only. It leaves macOS Spotlight settings alone.

| What you notice | What to do |
| --- | --- |
| A file you just saved appears in macOS Spotlight but is missing or shows an old size in Everywhere. | Try Spotlight refresh, especially during a large sync or build. |
| You keep **Live Updates** off and want to check individual files as you search. | Turn on Spotlight refresh and leave **Enable indexing** on. |
| Deleted files still appear, a folder is missing, or many results are stale. | Use [Live Updates](#manage-live-updates-and-startup-checks) or [schedule a full check](#schedule-full-checks). A filename lookup can't repair the whole index. |
| A network share or disconnected drive is out of date. | [Reconnect the location](#search-disconnected-volumes) and let Everywhere check it. Spotlight refresh skips these locations. |

**Try it with a specific filename**

1. Open **Settings → Indexing → Spotlight** and turn on **Refresh filename matches with Spotlight**. It's off by default. Changing it takes effect without a rebuild.
2. Leave **Enable indexing** on and wait for startup checks and scans to finish. The lookup runs only while indexing is idle. In **Search**, choose the **All** scope and select **All** or **Files** for the item kind.
3. For a file named `Invoice-1042.pdf`, type `invoice 1042` and pause. Leave **Aa** off for this example. Avoid ending a fragment with a period, which Spotlight can miss. A distinctive fragment helps because Everywhere checks at most 64 Spotlight matches. This limit doesn't apply to Everywhere's own results.
4. Once the file appears, try `invoice ext:pdf`. That search skips Spotlight and can find the file because Everywhere saved the update.

**What happens after you type**

Everywhere searches its saved index immediately. After about 350 milliseconds
without a change, it asks macOS Spotlight for filenames containing all your
terms, in any order. If Spotlight takes longer than two seconds, Everywhere
cancels the lookup. You still get the usual results if Spotlight is unavailable,
behind, or missing the file.

Spotlight supplies paths. Everywhere checks each one on disk, respecting your
exclusions, **Aa** and **Hidden** settings. It can add a regular file or refresh
its size, modification date and other indexed metadata. The containing folder
must already be indexed on an available local or removable drive. Folders and
symbolic links are skipped. Updates appear in the usual results list and stay
in the index when you turn the switch off.

The check runs once for the search. Changing the terms or turning the switch
off cancels a pending lookup. Sorting, scrolling or leaving the same query
open won't keep checking. Spotlight refresh never removes an entry, so after
a rename the old name can remain until Everywhere checks the folder.

**Which searches qualify?** Use plain filename fragments or a quoted phrase
such as `"annual report"`, with at least one term of three or more characters.
Filters like `invoice ext:pdf`, wildcards like `*.pdf`, OR, negation, restricted
scopes, **Folders**, **Word**, **Path**, regex and **Structured Search** all skip
the lookup. Everywhere still runs those searches against its own index.

Spotlight refresh searches filenames only and requires the usual file access.
For **Tag** and **Last Opened Date** criteria, use the separate
[Finder metadata setting](#choose-criteria).

The **When to use Spotlight refresh** link below the switch opens this topic.
See [how the background lookup works](SEARCH_PERFORMANCE.md#spotlight-filename-refresh)
for technical details.

### Schedule full checks

Open **Settings… → Indexing → Maintenance → Full checks** and choose **Daily**,
**Weekly**, or **Monthly** (every 30 days). The default is **Off**; journal replay remains
the normal way to catch up.

A scheduled full check walks all indexed folders and updates the existing index.
It keeps saved results available and does not discard the index like **Rebuild Index**.
The interval is measured from the last full baseline check, including checks needed
for startup recovery. Checks run while Everywhere is open and **Enable indexing** is
on, even when **Live Updates** is off. A check missed while the app was closed runs
after the startup delay. Checks wait for active or paused indexing to finish; they do
not replace or resume a paused scan. Disable indexing to stop scheduled checks as well.

The seven-day startup safety rule remains separate: choosing **Off** or **Monthly**
does not disable checks required to validate event history.

## Rebuild the index

Use **Search → Rebuild Index** or **Settings… → Indexing → Maintenance → Rebuild Index**.
Wait for the current operation to finish if the control is disabled.

A rebuild discards and reconstructs the search cache. It does not delete your files.
Results can be incomplete until scanning and search-index preparation finish.
If a folder times out during a rebuild or full check, Everywhere skips that folder
and continues scanning. Run a full check or rebuild again when the folder is responsive.
The current search refreshes automatically. If **Live Updates** is on, the **Live**
indicator shows when monitoring resumes. If a rebuild or live update encounters a
problem, check the message above the status bar or in **Settings… → Indexing → Maintenance**.
Use a rebuild after changing locations or exclusions, granting access to protected
folders, or investigating persistent missing/stale results.

## Troubleshoot missing results or shortcuts

### A file is missing

1. Clear the query and review **Aa**, **Word**, **Path**, **.\***, **Hidden**, and the kind filter.
2. Try a simple filename fragment.
3. Check that its folder is covered by Index Locations and not excluded by name.
4. Confirm that its volume is mounted and the app has permission to read it.
5. Resume any paused scan and let index preparation finish.
6. If macOS Spotlight already finds the file by name, try [refreshing filename matches with Spotlight](#refresh-filename-matches-with-spotlight).
7. Rebuild if results remain stale. Check **Settings… → Indexing → Maintenance** for an error message.

Hidden results depend on the item's dot-prefixed name. File contents are not searchable.
Some system locations are skipped by default. The status count is not proof that every
protected or excluded item was indexed.

Paths under `/System/Volumes` are excluded by default, including the Preboot volume.
To include them, remove `/System/Volumes` in **Settings → Built-in Exclusions**,
then choose **Search → Rebuild Index**. You can also add a specific folder there as an
explicit index location to override that built-in path exclusion. Different index
locations and exclusions can produce different result counts in other search apps.

### The global shortcut does nothing

1. Confirm Everywhere is running; look for its menu-bar icon.
2. Enable **Enable global shortcut** in **Settings → Shortcuts** and check the recorded shortcut.
   If it was cleared, use **Record Shortcut** or **Reset to ⌥ Space**.
3. Read any conflict or registration error shown below that setting; use **Retry Registration** when offered.
4. If another app uses the shortcut, record a different combination. macOS cannot report
   every other app's shortcut reservation.
5. Quit duplicate or older copies, then launch the version you installed or just built.

The menu-bar icon provides another way to bring the window forward.

### Startup is checking everything again

Review the full-check conditions above. A missing checkpoint after an interrupted first
scan, a configuration/volume change, or an old baseline can explain it. Allow one full
check to finish, then verify behavior on the next launch. Maintenance errors may indicate
that monitoring or checkpoint saving failed.

### Live results stopped changing

Enable Live Updates, finish or resume the startup scan, and check Maintenance for errors.
If the file was moved to an unindexed location or an unmounted volume, adjust the locations
or mount the volume. Rebuild if needed.

## Keyboard shortcuts

**⌘** = Command, **⌥** = Option, **⇧** = Shift. Except for the global shortcut, use these while Everywhere is active.

| Shortcut | Action |
| --- | --- |
| **⌥Space** (customizable) | Show/focus Everywhere while it is running and the shortcut is enabled |
| **⌘?** | Open Everywhere Help |
| **Escape** (syntax tips) | Dismiss tips without changing the query |
| **⌘F** | Focus the search field |
| **⌘K** | Clear the search and focus the field |
| **Return** (search field) | Focus results and select the first match without opening |
| **Return** (results) | Open the selected item(s) |
| **⌘O** | Open the selected item(s), or the first result |
| **↑ / ↓** (results) | Move the result selection |
| **Space** (results) or **⌘Y** | Quick Look the selected item(s) |
| **↑ / ↓** (search field) | Browse saved searches and restore your draft |
| **⌘R** | Show selection in Finder |
| **⌘I** | Get Info in Finder for the selected item(s), or the first result |
| **⌥⌘T** | Open selection's directory in Terminal |
| **⌘C** (results) | Copy selected files for Finder Paste; in the search field, copy selected text |
| **⇧⌘C** (results) | Copy selected paths, separated by newlines |
| **⌘Delete** (results) | Review the selected files and confirm moving them to the Trash |
| **⌥⌘C** | Toggle Match Case |
| **⌥⌘W** | Toggle Match Whole Words |
| **⌥⌘P** | Toggle Match Path |
| **⌥⌘X** | Toggle Regular Expressions |
| **⇧⌘H** | Toggle Hidden Files |
| **⌘,** | Open Settings |
| **⌘W** | Close the window; keep Everywhere running |
| **⌘Q** | Quit Everywhere |

### Index storage location

In **Settings → Index Storage**, use **Choose Existing…** to select a saved
Everywhere index, or **New File…** to choose where to build a new one. You can also enter
an absolute file path and click **Apply**. Quit and reopen Everywhere to use the selected
file. This does not move or copy the current index. **Use Default** restores
`~/Library/Application Support/Everywhere/index.sqlite` for the next launch.
Use a dedicated folder: the index's containing folder is excluded from indexing.

If the saved index cannot be opened, a notice explains that Everywhere is using a
temporary index for this session. Your saved location stays unchanged. Choose a writable
location in Settings before restarting. If temporary storage is also unavailable,
Everywhere shows an error and quits.

An incomplete directory read preserves its previously indexed entries. Permission
failures appear in the skipped count. Other read errors stop reconciliation and keep
the journal checkpoint from advancing; resolve the reported problem and restart to retry.

The active path is shown in Settings; **Show in Finder** reveals that file. The saved
item count loads independently of the startup countdown. A loading message or read
error is shown separately from a confirmed empty index. If a saved database has no
entries, indexing starts immediately when enabled. You can also choose another existing index.

### Database compaction

To reclaim unused space immediately, open **Settings → Index Storage** and
click **Compact Index Now**. This compacts the active index without rebuilding it and
shows a completion message. It works during the startup countdown or with indexing
disabled; wait for any running or paused scan to finish first. Manual compaction skips
the automatic size thresholds below and requires sufficient temporary disk space.

Everywhere checks for unused database space after indexing finishes and at most once an
hour while indexing is idle. It compacts the database when at least 128 MiB and 25% of
its pages are unused, provided sufficient temporary disk space is available. The status
shows **Compacting index…** while this runs. File updates may wait during compaction;
searches continue using the saved index. Checks are deferred while scanning, paused,
waiting for startup, or indexing is disabled.

The Settings window opens taller to show more options. Drag its edges or corners to resize it; its minimum size keeps controls readable.

### Appearance

In **Settings → General → Appearance**, choose **System**, **Light**, or **Dark**.
System follows the macOS appearance; changes apply immediately and are saved.
The search window displays the Everywhere icon in its title bar.

### Deleted files

Everywhere updates the index for files you move to the Trash from results even
with live updates off. If a scan is paused, the index update waits for it to resume.

With live updates enabled, filesystem events trigger reconciliation that removes deleted
files and deleted folders’ descendants from search results. Changes made while the app
is closed are caught up during startup indexing after the configured delay. While
indexing or live updates are disabled, saved results can remain stale. Rebuild the index
if needed. Removing entries frees space for reuse inside the database; compaction
reclaims disk space separately, as described above.

Terminal quick-select buttons in **Settings → Terminal** find **Ghostty**,
**iTerm2**, **Warp**, **kitty**, or Apple **Terminal**. They check system and user
Applications folders, Utilities folders, common Homebrew locations, and macOS’s
registered applications. A match saves and displays the application path immediately.
If no installation is found, a message appears and your current selection is retained.
You can still use **Choose Application…** to browse manually.

### Search memory and database format

**Settings → Search Performance → Keep filename index in memory** is on
by default. It speeds up plain filename, wildcard, OR, and negated searches by caching
packed names and metadata. The cache and selected sort order prepare in the background
after a brief typing pause while indexing is idle. Each new search cancels background
preparation, which resumes after searching settles. Small file
changes apply incrementally; large changes, external database edits, or busy indexing
may reload the cache. Full paths are reconstructed only for each requested page.
Filename queries with metadata filters, such as `type:image vacation`, also use the
cache, including OR groups and saved folder scopes. Folder membership is computed
from cached directory parent IDs, with up to three recent memberships retained
while directory structure is unchanged, including across file-only updates;
full paths are not built for every candidate. Regular expressions that match names
only can also use the cache within scopes, applying saved folder, name, and metadata
restrictions before evaluating the regex. Path matching uses SQLite-backed engines, and empty
location scopes retain the indexed recent-items ordering.

Turn the option off to release the cache and query SQLite directly. This uses less
active memory, but filename searches can be slower. The operating system and SQLite
still use their own caches; this option does not mean zero memory use. Choices apply
immediately and persist across launches.

Typing or clearing a query cancels obsolete work, and only the newest search updates
the table. Extending a plain query can reuse previous matches. For very broad
queries, searching the packed names again can be faster. Clearing the search shows
recently modified items, also loaded in pages. If the index changes between pages,
the search restarts at its first page so rows from different snapshots are not mixed.

SQLite FTS omits unused token-count records while preserving phrase searches.
Structured Search uses index format 5 for creation dates, file attributes, and
optional Finder metadata. Everywhere replaces older indexes on launch and
rebuilds them when indexing is enabled. Your files are unaffected. Reconnect
offline volumes to include them in the new index.

### Fast sorting and memory usage

The selected sort order prepares in the background after searches while indexing is
idle. When you sort by Name or Size, Everywhere can show the first pages of a broad
search before it finishes sorting the entire index. The match count is exact.
Everywhere keeps up to three combinations of sort column and direction.
Selective queries usually sort just their matches. Path searches reuse a prepared
order when available. The first broad query in a new sort order can take longer.
Small file changes update existing sort orders. Metadata changes preserve Name and
Path orders. Renaming a directory rebuilds Path orders using temporary directory
metadata without retaining full paths.

**Settings → Search Performance** shows indexed cache items, filename-cache
storage, and fast-sort storage. These figures estimate allocated arrays, excluding
other app memory and temporary work. Identical UTF-8 names share storage; candidate
and sort arrays use four-byte positions. Character masks skip impossible ASCII matches
without changing results. Turning memory indexing off releases the cache
and its sort orders through the next scheduled search.

### Exclude specific folders and name patterns

In **Settings → Built-in Exclusions**, review the default excluded paths
and names. Use a rule's minus button to remove it. Name rules apply to files and folders
anywhere, while path rules apply to the listed location and its descendants. Overlapping
rules still apply: removing a path rule does not remove a matching name rule.

Removed rules stay removed after restarting. **Restore Built-in Exclusions** restores
all default rules without changing custom exclusions. Rebuild the index after changes
to apply them to scans and live updates. The **Index Storage** section shows the one
locked exclusion: Everywhere's database folder, which prevents a loop of indexing its
own writes.

In **Settings → Custom Exclusions → Excluded Folders**, click **Exclude Folder…** to choose one
or more folders. Each selected folder and its contents are excluded; a different folder
with the same name is unaffected. Remove an entry with its minus button.

In **Excluded Name Patterns**, enter patterns separated by semicolons, then click **Add**:

- `*.tmp; *.log` excludes names ending in `.tmp` or `.log`.
- `cache-?` excludes names such as `cache-a`, but not `cache-archive`.
- `scratch` excludes that exact name. Use the **Names Containing** section to exclude
  any name containing a word instead.

Patterns ignore case and match whole names. `*` matches any text and `?` one character;
other symbols are literal. Matching folders and their descendants are also excluded.

Use **Search → Rebuild Index** after adding or removing exclusions. The rules then apply
to the initial scan and live updates. The app's index-storage folder is always excluded.

Live folder updates reuse the existing indexed folder tree.


## Settings navigation

Settings uses a category sidebar on the left and the selected controls on the right.
Choose General, Shortcuts, Terminal, or Updates for app preferences. Search Scopes, Path Aliases,
Search Performance, Indexing, Index Locations, Custom Exclusions, Built-in Exclusions, Index Storage, and
File Access each have a separate pane. Resize the window or scroll within a pane as needed.

## Updating Everywhere

Everywhere checks for new stable GitHub releases at startup and once a day while
running. When an update is available, choose **Install Update**, then **Install
and Relaunch** when prompted. Everywhere downloads and verifies the release,
replaces its app bundle, and reopens. Your saved settings and index are preserved;
a version that changes the index format may rebuild its cache.

In **Settings → Updates**:

- Turn off **Check for updates automatically** to stop startup and periodic checks.
- Enable **Download and install updates automatically** to opt into background
  updates, which can install when you quit. This is off by default. Some updates
  still require an installation prompt or macOS authorization.
- Choose **Check for Updates…** to check manually, even when automatic checks are off.
  The same command is in the **Everywhere** menu. Manual checks also show releases
  you previously chose to skip.

Use an installed, writable copy of Everywhere rather than running it inside a
mounted disk image. Network failures leave your current version usable; retry with
**Check for Updates…**. You can also update using Homebrew or the install script.
If you prefer Homebrew to manage updates, disable automatic checks in Everywhere.
Older versions without these controls need one manual update first.
