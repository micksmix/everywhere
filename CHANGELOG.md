# Changelog

## 1.20.0

- Add optional [Spotlight refresh](docs/USER_GUIDE.md#refresh-filename-matches-with-spotlight) for new and changed files in **Settings → Indexing**. It’s off by default.
- Speed up clearing searches, paging, extension filters and path matching. Sorting deep paths uses less memory.
- Keep folder dates current and skip automatic result refreshes while the window is hidden.

## 1.19.0

- Build visual queries in Structured Search with grouped filters, folder sizes, and optional indexing of Finder tags and last-opened dates ([#8](https://github.com/micksmix/everywhere/issues/8)).
- Move one or more files to the Trash from search results with **⌘Delete** or the context menu. Everywhere always asks for confirmation.
- Show results sooner when typing filename fragments or sorting the entire index by size.
- Everywhere automatically rebuilds older indexes once to add creation dates and file attributes. Reconnect offline drives to include them.

## 1.18.0

- Finish index rebuilds and full checks when a folder times out, so a slow cloud folder no longer interrupts the scan.
- Keep the indexed item count current with live changes and show indexing errors in the search window.

## 1.17.0

- Speed up wildcard and whole-word path searches and fix exact path matching for indexed root folders.
- Reduce the cost of folder-exclusion checks during indexing and live updates.
- Drag files and folders from results into Finder and other apps.
- Show search errors in the results area. Retry an invalid pattern with regex off, or expand an empty scoped search to all locations in one click.

## 1.16.0

- Add a Full Disk Access guide with a draggable Everywhere icon, an animated demo, and a shortcut to System Settings.
- Check access at launch even with a saved index, recheck when returning from System Settings, and remember the choice to continue with limited access.
- Fix the rebuild reminder to show a readable local date and dismiss it as soon as a rebuild starts.

## 1.15.0

- Resize search result columns beyond the window width and scroll horizontally ([#6](https://github.com/micksmix/everywhere/issues/6)).
- Add configurable folder aliases for the Path column ([#7](https://github.com/micksmix/everywhere/issues/7)).
- Fix slow location-scoped searches on large indexes, including recent items and Match Path ([#4](https://github.com/micksmix/everywhere/issues/4)).
- Speed up broad disk searches, shared-name cache operations, and scrolling through result pages.

## 1.14.0

- Make the menu bar icon minimize the search window back to the menu bar, not the Dock, and reliably restore it on the next click.
- Speed up repeated-name searches and reuse completed regex matches across pages and sort changes, with bounded caches and regression tests.
- Add native file copying with **⌘C** and path copying with **⇧⌘C** in results, preserving search-field text copying.

## 1.13.0

- Make Return in the search field select the first result and focus the list without opening anything; use arrow keys to navigate and Return again to open ([#5](https://github.com/micksmix/everywhere/issues/5)).
- Use the filename cache for scoped name searches, with reusable index-only folder membership, exact counts, and consistent filtering and sorting; switching locations does not scan or re-index files ([#4](https://github.com/micksmix/everywhere/issues/4)).
- Make the menu bar icon toggle the search window: click to open or restore it, then click again to minimize it. The global shortcut and **Open Everywhere** menu action continue to bring the window forward without minimizing it.
- Add fast performance regressions for search work, cache reuse, directory-rank storage, and batched live-update storms, with a focused `make test-performance` command.
- Apply saved scope filters before regex evaluation and retain folder-membership caches across file-only updates, avoiding unnecessary search work during live changes.

## 1.12.2

- Fix Live Updates switches to show the saved preference immediately, including during startup and paused scans; preserve startup delays and keep the live-monitoring indicator separate.
- Reduce scan CPU usage by limiting directory work to two workers and validating local volume identities without per-directory FSEvents daemon calls; see [scan CPU measurements](docs/MONITORING_PERFORMANCE.md#2026-11-04-bounded-scan-cpu-and-stable-recovery).
- Prevent unchanged location polls and overdue scheduled checks from repeatedly restarting failed full scans; retry after fixing the cause by rebuilding or re-enabling indexing.
- Preserve failed live-update batches for targeted retry instead of escalating errors into a new whole-index baseline.
- Keep one volume's successful updates from clearing another volume's failure, and restore unsupported-monitoring warnings after recovery.

## 1.12.1

- Fix CI compilation by simplifying indexed-root ordering.

## 1.12.0

- Keep searchable offline indexes per location, with volume classification, availability indicators, and identity-safe reconnection.
- Add named, pinned, and default search scopes combining folders with saved search expressions.
- Record global shortcuts directly, including punctuation and special keys, with conflict and registration feedback.
- Accelerate regex and folder-filtered searches while preserving Unicode matches and database size.

## 1.11.0

- Reduce live-update overhead with direct file-edit checks, bounded batching, and fewer database writes and search refreshes.
- Fix case-only filename changes, folder replacements, and root recovery while preserving journal replay correctness.

## 1.10.0

- Fix column sorting in the initial empty-search view; clearing the search restores recent items.

## 1.9.0

- Replay FSEvents per indexed volume; unrelated drives no longer trigger full checks. Existing checkpoints receive one full check after upgrading.
- Add optional daily, weekly, or monthly full checks in Indexing settings, off by default.

## 1.8.0

- Speed up longer literal filename searches with byte-position skipping, and avoid walking the full cached sort order for selective queries. Synthetic one-million-file benchmarks measured selective searches at 6.9 ms versus 11.4 ms and OR queries at 11.4 ms versus 20.9 ms; see [search performance measurements](docs/SEARCH_PERFORMANCE.md).
- Prioritize typing over background cache preparation: new searches cancel preparation, which resumes after a brief pause once searching settles and indexing is idle.
- Fix synchronization when reading whether the filename cache is loaded, and allow background preparation to restart after completion or cancellation.
- Keep the saved journal cursor before the earliest deferred file-system event when more edits arrive for the same folder, and preserve replay completion when a checkpoint write fails.
- Reuse compiled match-highlighting patterns across result cells and pages to reduce work while drawing and scrolling the table.
- Remove stale descendants when a folder is replaced by a file at the same path, while preserving the replacement entry and discovering new children if it becomes a folder again.
- Fix Path sorting to order complete paths case-insensitively across all search modes and pages, using temporary directory metadata and cached row orders without storing full paths in the index.

## 1.7.0

- Make the first filename search after launch fast: the packed filename cache now loads in the background starting when the app opens, and typing no longer cancels that load, so the first query waits for the remaining load instead of restarting it.
- Add missing built-in exclusions to exclusion lists saved by earlier versions, once per defaults update. Indexes that followed the firmlinked `/System/Volumes/Data` path are pruned at the next reconciliation, so files no longer appear twice under `/…` and `/System/Volumes/Data/…`.
- Recommend a full index rebuild in a notice below the results once the last rebuild is more than 30 days old, with a Rebuild Index button and a dismiss control; manual rebuilds reset the recommendation.

## 1.6.0

- During the startup countdown, the status-bar button now reads Resume and starts indexing immediately, skipping the remaining delay. Hold the countdown with Pause Indexing in the Search menu; Pause/Resume still pause and resume an active scan.

## 1.5.0

- Explain the macOS permission prompts: the one-time Desktop, Documents, Downloads, Photos, and removable/network volume prompts now carry Everywhere's explanation that it reads file names and metadata only, never file contents.
- Show a notice when a scan finishes with items macOS kept unreadable while Full Disk Access is denied: the skipped count plus an Open Full Disk Access Settings button. Dismissing it hides the notice for the session.
- Clarify Full Disk Access guidance in the setup dialog, Settings → File Access, and the user guide: which prompts to expect without it, that a grant belongs to the terminal when Everywhere is started from one, and how to re-answer a past Don't Allow with `tccutil`.

## 1.4.0

- Speed up regex searches by matching names in the packed filename cache with the same literal prefilter and regex semantics as the SQLite path; name-only regexes now reuse cached sort orders, so sorting regex results is fast.
- Ask for confirmation before opening files from double-click, Return, ⌘O, or the context menu; check Don't Ask Again in the dialog, or use Settings → General → Opening Files → Ask before opening files, to open immediately.
- Show Searching… in the status bar when a search takes longer than a fraction of a second, so slow re-sorts and broad queries no longer look unresponsive.

## 1.3.0

- Replace the Live Updates button with a switch that shows whether the file system is actually being watched and starts or stops watching immediately, independent of indexing scans and the startup delay.
- Center the app icon next to the Everywhere name in the main window's title bar.
- Ask before quitting whether to quit or minimize to the menu bar; enable Settings → General → Quitting → Always quit without asking to quit immediately.

## 1.2.0

- Make the main search window behave like a normal macOS window instead of staying above other windows.
- Speed up metadata-filtered filename searches such as `type:image vacation` by using the packed filename cache and SQLite literal prefilters while preserving exact counts, sorting, pagination, and disk/memory result parity.
- Make built-in indexing exclusions visible in Settings, including `/System/Volumes`, with individual remove controls, persistent changes, and a Restore Built-in Exclusions action. Explicit index locations can override built-in path exclusions; the app's own index folder remains a protected exclusion.
- Reorganize Settings into a sidebar with focused detail panes for general preferences, shortcuts, terminal selection, updates, search performance, indexing, locations, custom exclusions, built-in exclusions, index storage, and file access.
- Expand search-performance and exclusion documentation, including why results can differ from other search tools when system-volume paths are excluded.

## 1.1.0

- Add signed GitHub release updates via Sparkle: check on startup, check manually, optionally install automatically, and relaunch after updating; controls are in Settings → General → Updates.
- Add search filters: `ext:`, `type:`, `file:`, `folder:`, `size:`, and `dm:` (date modified), combinable with name terms, phrases, wildcards, `!`, and `|` groups; quoted filter tokens stay literal.
- Add folder scopes with `in:` (all descendants) and `parent:` (direct children), plus fast trailing-slash path-prefix searches via recursive index traversal.
- Add Quick Look previews: Space toggles the panel, ⌘Y and a context-menu item open it for the selection; the preview refreshes as selection or results change.
- Add match highlighting in the name and path columns of result rows.
- Add search history: ↑/↓ navigates previous queries, searches are remembered on open/reveal, and Help menu clears history; history persists between launches.
- Redesign the search row: search field, always-visible modifier toggles, kind filter, and a help button now sit in a row above the results instead of the toolbar.
- Add an offline Help window (WebKit) with Find on Page, Back/Forward navigation, and a Search Syntax entry; add a native help button with transient syntax-tips popover; generated help now embeds images.
- Speed up memory-cache searches: shared storage for duplicate names, ASCII character rejection masks, 32-bit cache positions, and reuse of repeated-name match decisions (19–42% lower median search times in benchmarks).
- Document filters, scopes, highlighting, history, and Quick Look in the user guide; record new benchmark results.

## 1.0.0

- Initial release.
