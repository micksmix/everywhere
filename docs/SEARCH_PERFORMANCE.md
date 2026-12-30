# Search performance measurements

Dated measurements from September–December 2026 on the development Mac using disposable synthetic indexes.
Sections describe the implementation at the time of each measurement; the final section
covers repeatable performance regressions, newly measured improvements, and open hotspots.
No real user index was opened or modified. These are local measurements, not latency or
memory guarantees for every disk, filename distribution, or folder depth.

## Earlier in-memory filename cache measurements

A release-build Swift harness created 1,000,000 files under one root. Names were
`project_<number>_unit.pas` every hundredth file and `project_<number>_source.swift`
otherwise. A `.pas` query returned 10,000 entries. Timings include matching, exact
counting, sorting, path reconstruction, and result construction; they exclude the UI's
then-current 90 ms typing debounce and drawing the table. The debounce was subsequently
removed, as described under Immediate search and paging.

| Mode | Measured time |
| --- | --- |
| Disk streaming, four runs | 719.9–754.3 ms |
| Memory, first search including loading | 213.5 ms |
| Memory, three subsequent searches | 46.8–47.7 ms |

The process's resident memory increased by 74,924,032 bytes (about 75 MB, or 71.5 MiB)
after loading and searching the cache. This is incremental cache-related memory, not
total application memory. The test process also retained SQLite and test-runner memory.
Longer names, larger result sets, Unicode matching, and different allocators can change
these figures. Full paths are not cached. The first load and the first search after an
index update take extra time to refresh the cache.

ASCII matching uses packed UTF-8 bytes; non-ASCII names or terms use Swift's lowercase
matching rules. Memory and disk modes use the same literal substring semantics,
filters, result limits, and ordering. At this stage, regex, whole-word, wildcard, and path searches went through SQLite-backed
engines, and clearing a search showed up to 10,000 recent entries. Filename wildcards now
use the packed cache when enabled, and the table loads 200-row pages without that cap.

A separate cancellation check stopped an ongoing million-row disk query after 12.7 ms
with cancellation scheduled at 10 ms. Subsequent searches succeeded. A disposable
AppKit harness exercised native search-field cancel-button dispatch, restored empty-query
results, a new query, and twenty rapid query/clear/replacement cycles. This was
programmatic native-control verification, not a physical mouse/keyboard UI test.

## SQLite size

A separate SQLite fixture used 1,000,000 synthetic rows with the production columns,
parent/name unique index, size and modification indexes, and name-only external-content
FTS5. Both databases were optimized, vacuumed, and checkpointed before size measurement.
Only the FTS `columnsize` option differed. These timings measure SQL retrieval and
sorting, not full application searches or path reconstruction.

| Format | Database bytes | MiB |
| --- | ---: | ---: |
| Previous FTS format | 140,156,928 | 133.7 |
| `columnsize=0` | 130,129,920 | 124.1 |

Savings: 10,027,008 bytes, or **7.2%** of the whole database in this fixture.

| FTS query, 10,000-row limit | Previous timing | New timing |
| --- | --- | --- |
| Token prefix `pas` | 8.26–8.46 ms | 8.37–8.69 ms |
| Common token `source` | 78.09–80.47 ms | 78.97–79.76 ms |
| Phrase `report txt` | 65.25–66.24 ms | 66.03–66.62 ms |

The removed records contain token counts used by ranking functions; Everywhere does
not rank with BM25. Full positional detail is retained for phrase queries. No full-path
column, second FTS column, or FTS prefix index was added. Existing size and modification
indexes remain. See [SQLite's columnsize documentation](https://www.sqlite.org/fts5.html#the_columnsize_option).

Schema version 3 rebuilds older cached indexes on launch. This follows the project's
existing cache replacement policy. It does not migrate old indexes or alter user files.

Long-running benchmark harnesses were removed after measurement. Permanent tests cover
literal punctuation, mid-token and Unicode matches, mode parity, filtered counts and
limits, cache refresh after writes/deletions, cancellation recovery, concurrent regex
searches, and phrase searches after FTS updates.

## Fast sorting and incremental refresh

A later release-build test on the same Mac used one million names with the same
`project_<number>_…` pattern. Sizes repeated modulo 1,000 and modification times modulo
3,000, exercising tie-breaking. Results were limited to 10,000 displayed entries.
These measurements include matching, counting, ordering, and path reconstruction.

| Query / operation | Time |
| --- | ---: |
| First `.pas`, including cache load | 204 ms |
| Repeated `.pas`, 10,000 matches | 40 ms |
| First `project`, name order, 1,000,000 matches | 65 ms |
| Repeated `project`, name order | 18 ms |
| First `project`, size order | 248 ms |
| Repeated `project`, size order | 21 ms |
| First `project`, modification order | 213 ms |
| Repeated `project`, modification order | 20 ms |
| Update one file, refresh three orders, and return `project` results | 76 ms |

The file write itself took 1.4 ms. After the update, instrumentation reported one
full cache load and one incremental refresh: it did not reload all filenames. A
cancelled refresh recovered on the next search with the changed metadata intact.

Allocated array storage was approximately 86.6 MB for packed rows, filenames, spare
capacity, and ID lookup ordering, plus 8.0 MB per cached sort order (24.0 MB for three).
This is an array-storage estimate, unlike the earlier resident-memory delta, and does
not include the process's other allocations. Orders are created lazily for broad
queries and capped at three. This trades bounded extra memory for faster repeated
sorting. Small updates merge changed entries into existing orders. Large change sets,
external writers, a busy writer during snapshot coordination, or accumulated unused
cache space can trigger a full reload.

The change journal and sort orders are in memory only: the SQLite schema remains at
version 3 with no additional persistent table or index. The synthetic file measured
138,174,464 bytes; this fixture's metadata distribution differs from the earlier size
comparison, so those file sizes should not be compared as a format change.

## Immediate search and paging (September 15, 2026)

The UI no longer waits 90 ms before starting a search. It requests 200 rows, appends
pages near the end of the loaded rows, and rejects pages from a different database
snapshot. Counts include only matching, visible results; the empty root is excluded.
The UI timer now includes scheduling and publication, but excludes table drawing.

A disposable release XCTest fixture created 100,000 files named `report-<number>.txt`
under `/projects/group-<number modulo 100>/`. The following single-run comparisons
include matching, exact counting, sorting, and path reconstruction. The old and new
10,000-row columns use the same query sequence. The new first-page column runs after
warming the cache and name sort. These are synthetic results, not measurements of
physical keystroke-to-screen latency or a benchmark against Everything itself.

| Query | Before, up to 10,000 rows | After, up to 10,000 rows | After, 200-row first page |
| --- | ---: | ---: | ---: |
| `re` | 39.6 ms, cold | 41.2 ms, cold | 2.12 ms |
| `rep` | 18.5 ms | 19.6 ms | 1.55 ms |
| `report-9` | 19.6 ms | 19.6 ms | 2.27 ms |
| `report-99` | 3.52 ms | 2.18 ms | 0.58 ms |
| `*.txt` | 209.7 ms | 22.25 ms | 4.12 ms |
| `report-99 \| group` | 210.4 ms | 5.77 ms | 3.71 ms |

With one million files in the same layout, warm first pages took 17.1 ms for `re`,
12.1 ms for the narrowing query `rep`, 2.54 ms for `report-99`, 36.5 ms for `*.txt`,
and 35.5 ms for the OR query. Preparing a fresh memory cache and name sort took
202.6 ms; the subsequent `re` page took 17.5 ms and its second page took 0.40 ms.
Cold starts and broad scans still cost time; background preparation moves the initial
load off the typing path when it completes before typing begins.

At 100,000 files, the estimated allocated arrays grew from 8.32 MB to 9.90 MB for a
broad query. The difference is the retained completed candidate list, which avoids
rescanning or sorting for subsequent pages. At one million files, total estimated
cache arrays were 109.1 MB with a broad candidate list and one sort order. These are
capacity-based estimates, not process resident memory. Only one candidate list is
retained, and at most three sort orders; disk mode releases them. No schema, persistent
index, full-path storage, or file-indexing algorithm changed.

### What was adopted from Everything

Everything documents an in-memory database and persistent fast-sort indexes
([Indexes](https://www.voidtools.com/support/everything/indexes/)). Its developer
attributes the performance of versions 1.4/1.5, written in C, to tight loops and
keeping hot data in CPU cache
([developer's explanation](https://www.voidtools.com/forum/viewtopic.php?t=9863)).
It also documents evaluating faster search conditions before slower ones
([Search functions](https://www.voidtools.com/support/everything/search_functions/)).

Everywhere now applies those principles with packed UTF-8 filename matching,
background sort preparation, compiled boolean/wildcard queries, and cheap literal
conditions before regex conditions. ASCII wildcards use a byte matcher; Unicode and
line-break cases preserve Foundation regex behavior. Literal queries that provably
narrow the previous query filter its completed candidate list, preserving its sort
order. Paging identical queries reuses that list directly. Index changes invalidate
it. These are adaptations of documented principles, not a claim to reproduce
Everything's undisclosed internal query engine. No speculative SIMD or parallel
scan implementation was added without evidence that it would improve this workload.

Regex, whole-word, and path searches remain SQLite-backed. Regex candidates are now
filtered before paging rather than truncated early. Their latency can still be
higher, and exact counting still requires examining all relevant candidates.

A disposable native AppKit/SwiftUI harness verified first-page loading, scroll-driven
page append, repeated query replacement, snapshot-change restart, and clearing. Its
650-file query published in 0.77 ms. This was programmatic native-control testing,
not a physical keyboard/mouse interaction test. Permanent tests cover paging across
engines and sort directions, filtered totals, narrowing/refinement, cache invalidation,
Unicode/boolean parity, and byte-glob equivalence to ICU for ASCII control characters.
The long-running benchmark and UI harness were not added to the repository.


## Shared names, masks, compact positions, and folder scopes (September 16, 2026)

A disposable release XCTest fixture created 100,000 files across 200 directories,
500 files per directory. The repeated-name fixture used `component-<file>.swift`;
the mostly unique fixture used `component-<directory>-<file>.swift`. Directory names
were `project-<directory>`. Each fixture prepared the cache and modification sort,
then ran this six-query sequence five times with 200-row pages:

`absent-zebra`, `component-42`, `*.swift !*1*`, `component`, `swift`, `42 | 72`.

The medians below summarize the 30 searches per fixture, including matching, exact
counts, sorting, and path materialization. They are mixed-workload medians, not a claim
that every query improves by the same percentage. Baseline and changed implementations
ran on the same Mac. The files, query sequence, page limit, and sort were unchanged.

| Fixture / measurement | Before | After |
| --- | ---: | ---: |
| Repeated names: median search | 3.05 ms | 1.79 ms |
| Mostly unique names: median search | 3.47 ms | 2.81 ms |
| Repeated names: cache and sort preparation | 33.71 ms | 37.40 ms |
| Mostly unique names: cache and sort preparation | 35.21 ms | 40.27 ms |
| Repeated names: estimated cache arrays including one sort | 8.70 MB | 6.75 MB |
| Mostly unique names: estimated cache arrays including one sort | 10.91 MB | 10.96 MB |

The tradeoff is approximately 42% and 19% lower mixed-query medians, respectively,
with 11–14% slower initial preparation. Repeated-name retained array storage fell
about 22%; mostly unique-name storage was nearly unchanged. These are decimal MB,
capacity-based retained-array estimates, not whole-process or peak resident memory.
The temporary hash table used while loading and the per-search match map are excluded.

Identical names share packed bytes after exact UTF-8 equality checks. Hash collisions
cannot merge different names. When more than half the loaded rows repeat names, a
search can reuse a name's matching decision, while kind and hidden filters remain
per-row. ASCII character masks only reject impossible matches; non-ASCII names bypass
them. Candidate and sort arrays now use checked 32-bit positions rather than 64-bit
positions. Database IDs remain 64-bit, and full paths remain absent from the cache.

A separate pass over the same fixtures compared `/project-42/*` (full-path wildcard
scan) with `in:/project-42` and `parent:/project-42` (tree scopes). Each returned exactly
500 matches, with a 200-row first page:

| Query | Measured time across the two fixtures |
| --- | ---: |
| `/project-42/*` | 445.8–453.9 ms |
| `in:/project-42` | 2.90–3.63 ms |
| `parent:/project-42` | 2.49–2.75 ms |

These queries are equivalent for this fixture because each selected directory contains
only files. `in:` includes descendants while `parent:` includes only direct children;
they differ when there are subdirectories. Tree scopes and simple absolute trailing-slash
prefix queries now use recursive SQLite parent traversal to restrict candidates before
name matching. Other path expressions still use the scan engine. Metadata-filter queries
also use SQLite-backed evaluation in both memory settings.

SQLite remains the sole persistent index; these changes leave schema version 4 unchanged.
No new binary snapshot, full-path column, or FTS prefix index was introduced. Permanent
tests cover shared-name and mask parity, Unicode, updates/deletions, sorted pages, filter
logic, case-sensitive scopes, separate roots, date boundaries, and cancellation. The
benchmark fixture was removed after measurement.

A disposable AppKit/SwiftUI app using an isolated database verified result highlighting
and history state. Native keyboard interaction additionally verified Space opening Quick
Look, Escape closing it, and Up/Down recalling a search and restoring its draft.

## Metadata-filter filename queries — September 16, 2026

A disposable release-build XCTest harness compared the previous implementation with
this change using 1,000,000 files under one root. Every 100,000th filename was
`Vacation-<number>.heic`; the remainder were `resource-<number>.png`. The query was
`type:image vacation`, sorted by descending size, and returned exactly ten files.
Three searches were measured in each mode. Memory measurements exclude cache loading
and sort preparation, as both were explicitly completed before searching.

| Mode | Before | After |
| --- | --- | --- |
| Disk | 465.5–472.2 ms | 194.8–196.0 ms |
| Warm memory cache | 462.5–468.1 ms | 2.3–2.4 ms |

Previously metadata-filter queries bypassed the memory cache and extracted extensions
for every candidate before matching names. Single-group filename queries without path
or folder conditions now match packed names first, then apply metadata filters only
to those candidates. Filtered candidates do not enter the ordinary literal-query reuse
cache. Disk searches conservatively prefilter positive ASCII literal terms in SQLite;
non-ASCII names bypass that prefilter to preserve Unicode matching.

These measurements include exact counts, result sorting, and returned path construction,
but exclude UI work. They do not measure the user's real index. Broad filters,
cache loading, OR groups, and folder/path conditions have different performance.
The harness and its generated indexes were temporary, outside the repository.

## Literal matching and cached sort selection — October 5, 2026

A disposable release XCTest fixture created one million unique filenames,
`resource-<number>.swift`, beneath one root, with sizes cycling through 97 values
and modification times through 101 values. The filename cache and ascending name
sort were prepared before measurement. Each query ran seven times with a 200-row
page limit; an unrelated absent query preceded each sample to prevent reuse of a
previous query's completed candidates. Values below are median engine times, including
exact counts and returned path construction, excluding cache loading and UI drawing.

| Query | Before | After |
| --- | ---: | ---: |
| `resource` | 29.34 ms | 24.98 ms |
| `resource-12345` | 11.41 ms | 6.90 ms |
| `missing-zebra` | 2.19 ms | 1.65 ms |
| `*.swift !*1*` | 81.43 ms | 74.93 ms |
| `resource-12345 \| resource-98765` | 20.94 ms | 11.38 ms |

The wildcard matcher did not change; its row reflects variation between benchmark runs.

ASCII literal terms of at least four bytes use a compiled, bounded skip table to
avoid testing every possible substring position. Short terms retain their simple
byte loop, and Unicode matching retains Swift lowercase semantics. Empty or single
matches bypass ordering; small candidate sets sort directly even when a full order
exists, except Path queries, which reuse a prepared path order to avoid rebuilding
directory metadata. Queries matching every live row reuse the cached order without a bitmap pass.
Narrowing and identical-query paging continue to reuse completed candidate lists.

Background preparation waits 100 ms after a completed search and is cancelled by
each new search or active indexing phase. It runs again after searches settle and
indexing becomes idle. This scheduling change was not included in the engine timings.

The results describe this synthetic filename distribution on the development Mac;
they are not real-index or end-to-end typing guarantees. No schema or persistent
index format changed. The benchmark was removed after measurement. Permanent tests
compare literal matching with Foundation across case modes, negation, ASCII control
bytes, long terms, and overlapping patterns; sorted-page tests compare sparse,
empty, and complete results with disk searches across cached sort directions.

## Compiled result highlighting — October 5, 2026

A disposable release XCTest harness compared the previous per-cell highlight
implementation with a compiled highlighter shared across cells. It used 200 names,
`Annual-Report-<number>.pdf`, and their paths beneath
`/Users/example/Documents/Annual Reports/`. The query was
`report annual ext:pdf !draft` with Match Path enabled. Both implementations produced
the same 1,200 ranges over the 400 name/path strings. Fifteen runs measured:

| Highlight calculation | Median |
| --- | ---: |
| Previous per-cell query parsing and pattern compilation | 3.06 ms |
| One compiled highlighter, including its preparation | 0.54 ms |

The table now keeps compiled name/path patterns until the query text or matching
options change. Paging, sorting, and kind/hidden-filter changes reuse those patterns.
This measurement isolates highlight calculation; it does not include database
search, attributed-string construction, AppKit layout, or drawing. The disposable
benchmark was removed. Permanent tests cover name/path routing, quoted filter text,
Unicode ranges, invalid regexes, empty regex matches, and configuration invalidation.

## Complete-path sorting — October 5, 2026

Path sorting previously ordered entries by their database IDs, which follow scan
insertion order. It now compares complete paths case-insensitively before selecting
pages, including literal, wildcard/boolean, metadata-filtered, whole-word, regex,
and Match Path searches. Empty searches retain their recently modified ordering.

A disposable release harness, compiled with Swift whole-module optimization, created
one million files in 1,000 directories beneath
`/Users/benchmark/Documents/projects`. Directory and file names were inserted in
reverse numeric order; each directory contained the same 1,000 `record-<number>.txt`
names. The ascending name order was prepared before preparing Path order. Seven
samples per query used a 200-row limit and an absent query between samples to avoid
candidate reuse. Times include matching, exact counts, and returned path construction,
excluding initial cache loading and UI drawing.

| Operation | Previous ID ordering (incorrect) | Complete-path ordering |
| --- | ---: | ---: |
| Prepare Path order after name preparation | 6.89 ms | 46.79 ms |
| `record`, median | 14.28 ms | 13.73 ms |
| `record-999`, median | 4.06 ms | 4.43 ms |
| Next `record` page with candidate reuse | 0.33 ms | 0.31 ms |
| `record-999`, disk mode, single sample | 160.53 ms | 184.80 ms |

The previous implementation failed the first-page lexical-order check; the new one
passed. These timings compare the cost of adding correct ordering, not equivalent
results. Initial cache loading and name preparation took 547 ms before and 498 ms
after; that difference is run variation, not an optimization measured here. A cold
Path order can cost more, and disk searches must load directory metadata and sort
matches. The small warm-query differences should not be treated as speed guarantees.

Path preparation groups row positions by parent, reuses an available name order,
and merges the groups using directory-prefix ranks. Ancestor comparisons stream name
components; Unicode comparisons construct temporary strings when needed. Directory
metadata and ancestor-ID chains are released after each search or preparation. No
full paths are retained in the filename cache or stored in SQLite. Cached orders
remain four-byte positions, with at most three orders. Metadata-only patches preserve
name/path orders; directory placement or name changes invalidate path orders.

Estimated retained cache and sort arrays were unchanged at 70,938,400 bytes in both
runs; the database was unchanged at 108,118,016 bytes. Temporary directory-rank
storage was estimated at 148,453 bytes for this fixture. These estimates exclude
other temporary grouping/merge arrays, allocator overhead, and whole-process memory;
directory work grows with directory count and hierarchy depth.

Permanent tests compare actual materialized paths with Foundation ordering across
case variants, punctuation, Unicode equivalents, overlapping roots, both directions,
and pages. They also cover metadata updates, large incremental additions, subtree
deletions, and cancellation. The benchmark remains a disposable local harness.
A separate isolated AppKit harness verified native Path sort descriptors in both
directions and continued ordering after loading another page. It also checked query
replacement and highlight refreshes programmatically; physical keyboard/mouse input
and end-to-end drawing latency were not measured.

## Regex and folder-scope filtering — November 4, 2026

A disposable release XCTest indexed one million synthetic file entries in a single
`/benchmark` root, in 100 batches of 10,000. Every hundredth filename was
`project_<number>_unit.pas`; the others were
`workspace_<number>_component_filename.swift`. Searches requested 200 rows, included
exact totals and returned path construction, and used one warm-up plus five timed
runs. The table reports medians; initial cache loading and AppKit drawing are excluded.

| Search | Before | After |
| --- | ---: | ---: |
| Missing regex `component_filename_missing`, memory | 13.41 ms | 1.75 ms |
| Regex `unit\.pas$`, memory, 10,000 matches | 33.05 ms | 12.73 ms |
| Missing regex, disk | 139.62 ms | 119.44 ms |
| Regex `unit\.pas$`, disk | 115.05 ms | 92.44 ms |
| `ext:pas unit`, disk | 344.30 ms | 111.85 ms |
| `in:/benchmark unit`, memory mode with SQL scope filtering | 868.60 ms | 151.08 ms |
| Repeated missing literal, memory | 0.067 ms | 0.067 ms |
| Repeated `.pas` literal, memory | 0.292 ms | 0.323 ms |

Regex name filtering now shares the compiled ASCII skip matcher and conservative
character masks used by literal searches, and reuses regex decisions for identical
cached names. Non-ASCII names bypass the ASCII prefilter: Unicode case folding can
match ASCII regex text against names such as `Kelvin.txt` and `ſample.txt`.
Disk prefilters now avoid redundant ASCII lowercasing and retain Unicode candidates
using UTF-8 byte/character lengths before the exact Swift/regex match.

Folder scopes recurse through directories rather than materializing a recursive row
for every file. Repeated folder restrictions across OR branches share one CTE.
The folder comparison above was measured immediately before and after these scope
optimizations; the other baseline rows use the initial 1.11.0 implementation.
A new empty location-only scope counted all one million results and returned the
recent 200 in 100.09 ms (disk) / 101.08 ms (memory enabled), using SQL's modified-time
index and limit rather than sorting every entry in Swift. A saved folder scope with
`ext:pas | ext:swift` plus typed `unit` took 214.81 / 219.31 ms. These two new-scope
measurements have no equivalent pre-feature baseline.

The database remained exactly 171,483,136 bytes before and after; no schema or
persistent index changed. Construction took 3.63 / 3.45 seconds, which is not an
indexing improvement claim. Unchanged disk literal paths varied from 194.98 to
206.52 ms (missing) and 231.45 to 247.78 ms (`.pas`); memory extension filtering
varied from 21.44 to 21.93 ms. Treat these small shifts as run variation, not gains.
The fixture has unusually few directories and mostly ASCII, unique names; it does
not predict deep trees, real network latency, cold starts, or end-to-end typing.
The temporary benchmark was removed. Permanent tests cover escaped regex literals,
Unicode case folding, shared names, scope unions/negation/OR, recent-item ties,
pagination, cancellation, and memory/disk parity after updates.

## Cached location scopes — November 5, 2026

A disposable release XCTest indexed one million synthetic files across 1,000 folders,
with half under `/benchmark/Home` and half under `/benchmark/NAS`. Every hundredth
name was `project_<number>_unit.pas`; the others were
`workspace_<number>_component_filename.swift`. Each search requested 200 rows with
exact totals and returned paths. The filename index was prepared first; the table
reports medians of five identical searches after one warm-up, before and after the
scoped-cache fix.

| Search | Before | After |
| --- | ---: | ---: |
| All: missing literal, memory | 0.064 ms | 0.066 ms |
| Home: missing literal, memory | 132.95 ms | 0.037 ms |
| All: `unit`, memory, 10,000 matches | 0.50 ms | 0.55 ms |
| Home: `unit`, memory, 5,000 matches | 124.06 ms | 0.52 ms |
| Disk (`/benchmark`): `unit`, memory | 194.31 ms | 0.62 ms |
| NAS: saved `ext:pas \| ext:swift` plus `unit`, memory | 211.03 ms | 0.54 ms |
| Home: regex `unit\.pas$`, memory | 317.87 ms | 13.47 ms |
| Home: empty recent-items search, memory enabled | 198.69 ms | 201.09 ms |
| Home: `unit`, disk mode | 126.27 ms | 132.37 ms |

Repeated filename queries can reuse completed candidates, now including scoped and
metadata-filtered results. The table was recorded after directory-membership caching;
a final follow-up also eliminated duplicate name matching across identical OR groups.
To separate candidate reuse from scope filtering itself, that follow-up invalidated
the candidate list before each timed search while retaining folder memberships.
Fresh `unit` searches took 17.69 ms for All, 20.16 ms for Home, 20.25 ms for Disk,
and 21.67 ms for NAS with its saved OR expression. A fresh missing Home query took
1.86 ms. First-use Home membership construction plus the missing query took 2.65 ms
in the table's run, with the filename index already loaded. These are not cold
database or application-startup measurements.

Folder scopes now expand cached directory parent IDs, retaining at most three
recent memberships; repeated restrictions within one query share the same sets.
Memberships and directory ancestry are invalidated on cache patches or reloads.
No per-file full paths, filesystem scans, network requests, or re-indexing are
needed to filter a scope. Paths are reconstructed only for the returned page.
The three cached memberships plus directory ancestry added an estimated 49,191 bytes
of allocated ID/key storage on this fixture, not whole-process resident memory or
all temporary/container overhead. The database remained exactly 179,789,824 bytes
before and after, with no schema or persistent index changes.

Empty location searches deliberately retain the SQL modified-time index rather than
sorting the entire cached scope. Their small timing shift, disk-mode variation, and
unscoped repeated-search variation are not improvement claims. The fixture is shallow
and mostly ASCII with unique filenames; it does not predict real network latency,
deep directory trees, cold starts, or end-to-end typing/drawing. The temporary
benchmark was removed. Permanent regressions cover cold and warm scoped parity,
correlated OR/negation, scope switching and candidate narrowing, sorting/paging,
local and external updates, cache eviction/cancellation, and optional regex groups.

## Scoped SQLite searches — December 2, 2026

A disposable release probe reproduced the slow location switch on an index with
921,600 synthetic files and 48,495 directory rows across three roots. With a single
root selected, SQLite chose an automatic index on the directory flag and repeatedly
examined directories while expanding the scope. Recursive lookups now seek children
by parent in the existing index. Skipping empty root-ID checks also lets SQLite use
the parent index for selective scopes. Early scoped recent pages can use a bounded
prefix of the modified-time index, with an exact count and a fallback for sparse pages.
Scoped Match Path queries reuse up to 4,096 directory prefixes per search.

| Search | Before | After |
| --- | ---: | ---: |
| Empty network-shaped location scope | 34,243.77 ms | 77.28 ms |
| Empty explicit scope across three locations | 580.54 ms | 287.45 ms |
| Network-shaped scope, rare Match Path literal, disk mode | 721.00 ms | 52.92 ms |

Timings are medians of three Core searches for up to 200 rows with hidden files
excluded. The empty searches used fresh database connections with the OS cache warm.
The literal used a smaller fixture with 115,200 files and 6,075 directory rows.
Exact totals were identical before and after. The probe used no mounted-share I/O
and did not measure app rendering or the reporter’s index.

## Faster result pages — December 2, 2026

In disk mode, searches that sort in Swift now keep only enough matches for the
requested page when its end falls within the first 16,384 results. The scan
still counts all matches, and larger page ranges use a full sort.

A disposable release probe used 393,216 files across 6,144 leaf folders, with
repeated filenames, mixed case and Unicode. The medians below are from three
searches per case with the OS and SQLite caches warm and a 200-row page. All
12 cases returned identical totals, ordered IDs, and full paths.

| Disk search | Before | After |
| --- | ---: | ---: |
| Broad Name sort, first page | 4,349.43 ms | 376.49 ms |
| Broad Name sort, second page | 4,394.13 ms | 380.28 ms |
| Broad Name sort, offset 10,000 | 4,482.71 ms | 756.28 ms |
| Broad Path sort, first page | 2,110.28 ms | 206.78 ms |
| Broad Size sort, first page | 2,171.13 ms | 144.23 ms |
| Broad Date Modified sort, first page | 2,013.01 ms | 142.42 ms |
| Narrow Name search, eight matches | 146.71 ms | 135.77 ms |

In a release probe with 327,680 files sharing 1,024 distinct names, prepared
name-order rebuild time fell from 290.19 to 229.73 ms, and a broad literal
search fell from 1.77 to 0.52 ms. A size-only update with Size, Kind, and Date
Modified orders prepared fell from 16.08 to 7.13 ms. The packed cache used the
same estimated array storage.

The table now appends new results while keeping visible rows in place when
the query, snapshot, and display settings are unchanged. In an AppKit probe
with 25 visible rows and five columns, the median table update for a supplied
200-row append fell from 9.11 to 0.114 ms. Selection and scroll position were
preserved. The benchmark fixtures were synthetic.

## Full-path search, December 5, 2026

Everywhere 1.17.0 prepares wildcard and whole-word matchers once per search.
For queries that combine filename and path terms, it checks the filename first
and only reconstructs a path when the remaining terms require it.

| Search | 1.16.0 | 1.17.0 | Matches |
| --- | ---: | ---: | ---: |
| Wildcard path `/project-42/report-*.swift` | 404.10 ms | 16.52 ms | 100 |
| Whole-word `project-42` with Match Path | 100.46 ms | 36.83 ms | 100 |
| Filename and path `report-3 /project-42/rep*` | 91.74 ms | 12.89 ms | 11 |
| Literal path `/project-42/report` | 90.99 ms | 15.22 ms | 100 |
| Regex with Match Path (control) | 25.70 ms | 26.21 ms | 100 |

A disposable optimized build searched a synthetic SQLite index of 50,000 files
across 500 directories with a 200-row limit and the Files filter. Times are
medians of five searches after one warm-up. These measurements cover the core
search through result construction and exclude table rendering.

## Typing filename fragments, December 20, 2026

A release build on an eight-core Apple M1 Mac with 16 GiB of RAM searched
one million synthetic files under 10,000 folders. Each filename used one of
20 mixed-case stems, a permuted hexadecimal number and one of 13 extensions.
Every twentieth name included `-Résumé`. The same temporary database was used
for both builds. The baseline was commit `7d4e7f0`.

| Search | Before | After | Matches |
| --- | ---: | ---: | ---: |
| Cold `r`, including cache load | 3,034 ms | 597 ms | 345,088 |
| Warm `r` | 93.5 ms | 22.2 ms | 345,088 |
| `r` → `re` | 140.1 ms | 27.5 ms | 150,095 |
| `re` → `rep` | 36.2 ms | 9.8 ms | 49,999 |
| `e` → `en` | 280.4 ms | 30.4 ms | 150,000 |
| Mid-name fragment `port` | 91.0 ms | 26.2 ms | 49,999 |
| Unicode fragment `rés` | 810.2 ms | 26.5 ms | 50,000 |
| Wildcard `*.js` as a control | 83.0 ms | 79.8 ms | 76,924 |

Each search counted all matches and returned up to 200 rows in ascending Name
order with paths. The cold row is the median of three alternating launches of
the harness with an empty Swift cache and the filesystem cache left in place.
Warm rows are medians of five runs after one warm-up with the cache and Name
order prepared. The harness typed sequences such as `r`, `re`, `rep`, `repo`,
`report`, `report_1` in order. It also tried unrelated fragments such as `port`.
The timings exclude table drawing and real keystroke delivery.

The two builds returned identical counts and ordered first-page IDs, paths,
sizes and modification dates for 22 queries on this index and 20 each on two
other million-file fixtures. For `e` → `en`, the ASCII-only fixture went from
212.9 to 8.3 ms and a fixture with 300,000 distinct filenames went from 138.0
to 30.7 ms. The mixed database stayed at 137,617,408 bytes. Both builds reported
84,082,568 bytes of cache arrays after a miss and 4,046,816 bytes for Name order.
These estimates exclude temporary allocations and other process memory.

The full Name sort still took about 2.4 seconds on the mixed fixture when
prepared separately. Until that order is ready, the cost of selecting a page
can recur. For example, in the cold sequence `rep` → `repo` took 9.3 ms before
and 9.9 ms after. Disk mode still streams names. A single disk `port` query
took about 400 ms in both builds. The disposable harness used no real user index.

### What changed in Swift

- The 64-bit character mask assigns separate bits to folded ASCII letters,
  digits and common punctuation. A single case-insensitive character with
  its own bit can be answered directly for ASCII filenames. Unicode names
  bypass the mask. A non-ASCII query can rule out ASCII names only if its
  canonical decomposition still contains non-ASCII characters.
- Single fragments with at least 8,192 candidates can use up to four workers.
  Each reads an immutable slice of the cache and returns positions. Combining
  slices in their original order preserves an existing sort. The extra workers
  trade some CPU and temporary arrays for lower latency.
- Following a very broad sorted result can mean jumping around memory on
  every comparison. When the prior matches exceed a quarter of the index and
  the requested sort is cached, a new literal can scan in ID order instead.
  Smaller refinements and identical requests reuse their completed candidates.
- Before Name order is ready, a broad search can use a bounded heap for early
  pages. It retains all matching positions for refinement and tracks whether
  they are sorted. Background preparation can still build the full order.
  Cold loads, repeated paging before preparation finishes, and Unicode-heavy
  indexes can still take longer.

### Why keep SQLite for storage?

With **Keep filename index in memory** enabled, Swift matches ordinary filename
fragments against packed names. SQLite provides the read snapshot, incremental
updates and full paths for the displayed page. Changing the storage engine alone
would leave the per-keystroke matching and sorting work in place.

| Option | Fit for filename fragments |
| --- | --- |
| [Tantivy n-grams](https://docs.rs/tantivy/latest/tantivy/tokenizer/struct.NgramTokenizer.html) | A plausible embedded search engine for selective fragments. Inner n-grams can find candidates anywhere in a filename. The app would need a Rust bridge, exact verification of combined grams, and synchronization with live updates. |
| [LMDB](https://github.com/LMDB/lmdb/blob/mdb.master/libraries/liblmdb/lmdb.h#L4-L25) | A memory-mapped B-tree fits snapshot reads. Key ordering alone cannot locate a fragment in the middle of a name, so a separate search structure would still be needed. |
| [DuckDB](https://duckdb.org/docs/2.0/sql/indexes) | Built-in min-max and adaptive radix tree indexes serve ranges and selective lookups. Neither directly indexes arbitrary substrings. |
| [SQLite FTS5 trigrams](https://www.sqlite.org/fts5.html#the_trigram_tokenizer) | Useful for some disk queries of three or more characters. The first two keystrokes need a fallback, and a second set of postings costs space and update time. |

These are design comparisons. Only SQLite and the Swift search code were timed.
A separate SQL-only experiment counted matches in 200,000 synthetic filenames.
Every hundredth name was `project_<i>_unit.pas`, the rest
`workspace_<i>_component_filename.swift`. An extra external-content trigram
index with `detail=none` and `columnsize=0` increased compacted database size
by 26.6%. Median time to count matches over five warm `LIKE` queries fell from 16.41 to 1.12 ms
for `.pas` (2,000 matches), but rose from 15.04 to 84.06 ms for `space`
(198,000 matches). These timings exclude Swift verification, sorting, path
construction and drawing. The experiment used an isolated in-memory database.

## Sorting the whole index by Size, December 20, 2026

Clicking **Size** with an empty query previously matched every filename
and sorted all positions in memory before returning a page. Now an unfiltered
request can start with the live row positions. While the full order is
unavailable, broad requests can select the early pages with a bounded heap.
With ascending Name order available, a stable byte-wise radix sort prepares
the full Size order in the background. Equal sizes retain ascending name and
ID order in either direction. The sort uses temporary position arrays and
keeps the existing limit of three cached orders.

Before the cache loads, or in disk mode, early unscoped pages use the existing
SQLite size index. A separate count in the same snapshot includes all matching
items. The ordered scan continues through every entry tied with the last size
on the page, so Swift can apply the same Unicode name and ID comparison.
This can involve many rows when folders and empty files share size zero.
Opening and clearing a search still use the recent-items query.

A disposable release harness on an Apple M1 used 1,000,000 synthetic files
under 50,000 folders. Each folder had one empty file, five files with sizes
cycling through a small range and 14 with widely distributed sizes. Some names
included accented letters. The table reports medians of three runs, including
exact totals and 200 returned paths. The harness requested pages at offsets
0 and 200 smallest first, then repeated them largest first, with no background
preparation between requests. The loaded-cache runs started with ascending
Name order prepared. The cold runs started with a new database connection
and no Swift cache. UI rendering and physical disk latency were not measured.

| Whole-index Size page | Before | After |
| --- | ---: | ---: |
| Loaded cache, smallest first | 790.9 ms | 8.7 ms |
| Loaded cache, largest first | 774.4 ms | 5.6 ms |
| Cold cache, smallest first | 1,238.0 ms | 72.4 ms |
| Disk mode, smallest first | 320.8 ms | 74.4 ms |
| Disk mode, largest first | 298.2 ms | 4.0 ms |
| Loaded cache, second page smallest first, before background work | 1.0 ms | 10.0 ms |
| Cold sequence, second page smallest first, before background work | 0.9 ms | 78.6 ms |
| Loaded cache, third page after descending Size preparation | 0.8 ms | 1.0 ms |

Deferring the full sort makes the first click faster. Until preparation
finishes, scrolling can repeat the page selection work. All 13 compared pages
had identical totals, ordered IDs, sizes and paths. The database remained
130,514,944 bytes with no new persistent index.

In a separate three-run test with ascending Name order available, preparing the
entire ascending Size order took a median of 72.4 ms, down from 788.8 ms.
Reversing the sort after that preparation returned the largest 200 items
in 5.8 ms, down from 822.5 ms. Without ascending Name order, full preparation
still uses comparison sorting.

## Structured Search metadata, December 20, 2026

An isolated local fixture contained 100 directories with 500 one-byte PDF files
each and a named root (50,101 rows). Each build used five fresh SQLite indexes,
the bulk reader and final FTS preparation, with optional Finder metadata off.
The harness compiled EverywhereCore with Swift optimization and measured these
medians on the same machine and files.

| Measure | Format 4 | Format 5 |
| --- | ---: | ---: |
| Bulk indexing, including FTS | 382 ms | 395 ms |
| Closed database | 6,045,696 bytes | 6,455,296 bytes |
| Prepare memory index and Name order | 46.7 ms | 46.2 ms |
| Cached typed name and extension search | 0.55 ms | 0.55 ms |

For each build the search timing uses the median of the middle timings from
20 distinct queries such as `report-7- ext:pdf`, returning 50 rows. This checks
the default search workflow after adding creation dates and file flags. The
numbers exclude UI work. They do not measure network volumes, Finder tag and
last-opened metadata collection, or the cost of calculating folder sizes.

## Performance regression coverage — November 5, 2026

Run the small committed regression suites with:

```sh
make test-performance
```

This runs release-mode XCTest filtered to `PerformanceTests`. These tests also run
with `make test`. They use isolated temporary databases and filesystem trees.
Budgets constrain observable work and estimated allocated storage. The focused
suites took about 2.6 seconds excluding compilation on this Mac in December 2026.

- [Search regressions](../Tests/EverywhereCoreTests/SearchPerformanceTests.swift)
  check cold and prepared filename pages against disk results, Size ties across
  pages and index changes, cancellation during page sorting, regex evaluations,
  directory-membership loads, retained sort arrays and name bytes. A 1,280-file fixture requires only 128 regex evaluations for its 128-file
  scope, and 32 for a saved name/size predicate, rather than 1,280 each. Repeated
  basenames must share regex decisions without sharing row-specific scope/metadata
  decisions. Other budgets cover correlated OR filters, conservative Unicode handling,
  cooperative cancellation/recovery, sparse sorting, paging without extra retained
  storage, and metadata patches without name-buffer growth. File-only changes retain
  directory membership; directory renames/kind changes and deletion of the omitted
  empty-name `/` root still invalidate it.
- [Indexing regressions](../Tests/EverywhereCoreTests/IndexingPerformanceTests.swift)
  send up to 2,048 synthetic events through real batching/reconciliation. Eight unique
  file edits require eight point checks and eight row writes, not one check per event.
  Unchanged replay and repeated wide-directory checks require zero writes, deletions,
  data-version advances, or cache refreshes. Other cases budget ordinary directory
  discovery, overlapping recursive events, unrelated-subtree avoidance, and bounded
  pending-overflow recovery across two roots. Fixtures contain at most 192 files and
  do not sleep or start FSEvents streams.
- [Directory-rank regressions](../Tests/EverywhereCoreTests/PathSortPerformanceTests.swift)
  limit estimated storage growth to 2.75 times when doubling the directory count
  for both siblings and a deep chain. They also compare deep branches with full
  path strings, including case differences, punctuation and Unicode.

### Measured search fixes

A disposable release XCTest created 50,000 distinct `report-<directory>-<number>.txt`
files: 500 directories with 100 files each, every tenth directory below `/Home`,
the others below `/Volumes/NAS`. File sizes and modification times equal the file
number. There are 503 nonempty directory entries plus the empty-name `/` root.
The environment reported macOS 27.2 (26B123), 16 logical processors, and 48 GiB RAM.

A separate initial filename-cache load plus name-sort preparation took 22.00 ms
before / 23.05 ms after. The table excludes that work and fixture ingestion. Each
case used one warm-up and five timed runs, reporting the median of monotonic elapsed
time. Searches include exact counts, sorting, up to 200 returned rows, and absolute
path materialization. Baseline and final runs used the same fixture and settings.

| Workload | Before | After | Exact matches |
| --- | ---: | ---: | ---: |
| Unscoped regex `^report-[0-9]+-[0-9]+\.txt$` | 17.70 ms | 17.71 ms | 50,000 |
| Same regex, `/Home` scope | 17.98 ms | 3.18 ms | 5,000 |
| Same regex, saved `report-0- size:>=50B` expression | 18.98 ms | 1.95 ms | 50 |
| Fresh scoped name candidates, no patch | 0.123 ms | 0.124 ms | 0 |
| Fresh scoped name candidates after one file metadata patch | 0.288 ms | 0.124 ms | 0 |

Regex now applies the original correlated folder/name/metadata groups before calling
Foundation's regex engine. Cheap ASCII guaranteed-literal rejection still happens
before extension/name-filter decoding; non-ASCII names retain conservative matching.
Regex memoization stores name-only decisions, never a row's scope or metadata rejection.
Folder membership and the directory-parent graph now survive file-only patches,
including moves. A directory topology/name/kind change invalidates them.

The fresh-candidate query was `zzzzz-not-found` scoped to `/Home`; before every timed
run, `qqqqq-different-miss` cleared reusable name candidates. The patched variant
also updated one existing file's size/modified time before timing. This isolates
first-search refresh work, not SQL write latency. Other final warm medians were
0.374 ms for the first scoped name page, 0.311 ms at offset 4,000, 0.340 ms for scoped
Path sorting, and 12.20 ms for the equivalent disk-mode scoped name query. These
warm-page figures are context, not improvement claims. Saved `ext:txt` plus a sparse
`report-report` regex still took 28.82 ms versus 16.17 ms unscoped, despite zero
matches; this remaining overhead is not claimed fixed.

These are shallow, ASCII-heavy, local synthetic measurements, not UI latency or
network-filesystem guarantees. No schema, persistent index, or stored full path was
added. The large profiling XCTest was removed after measuring; it is not part of
normal CI or the focused target. To repeat the timings, recreate the fixture above
in a disposable `LocalPerformanceProfileTests` XCTest class and run
`swift test -c release --filter LocalPerformanceProfileTests`,
keeping fixture setup and cache preparation outside the timed search loops.

### Recent items and result paths, December 2026

A short sample of the running 1.19.0 app during filesystem activity showed repeated
time in the recent-items count and in filename-cache updates. The default empty
search now uses SQLite's unfiltered count and subtracts the empty-name root.
Filtered searches still count their exact matches. Each page resolves the paths of
distinct parents once, then appends the names already selected. Match Path scans
reuse a prepared recursive statement and up to 4,096 directory prefixes within a
search. Automatic refreshes wait while the main window is hidden or fully covered.

A disposable Swift harness compared `c410b04` with these changes using
`swiftc -O -whole-module-optimization`. It created 2,000 folders named
`batch-<number>` under `/Users/demo/Documents/Projects/reports` with 100 files
each, named `report-0000-00.txt` through `report-1999-99.txt`. Each batch was
inserted immediately after its directory. A second layout inserted all 10,000
directories before their 20 files each. Both used isolated databases, a prepared
filename cache and Name order, exact totals and a page limit of 200.

Each range covers the medians of two runs, reversing the order of the versions
in the second run. Each run used one warm-up and 11 timed searches. These are
warm search times excluding indexing, rendering and the optional Spotlight query.

| Search | Matches | Before | After |
| --- | ---: | ---: | ---: |
| Empty, first page | 202,005 | 8.18–8.29 ms | 0.20–0.21 ms |
| Empty, offset 2,000 | 202,005 | 8.44–8.62 ms | 0.64–0.65 ms |
| Repeated `report-`, two parents on the page | 200,000 | 1.03–1.05 ms | 0.10–0.11 ms |
| Repeated `-21.txt`, 200 parents on the page | 2,000 | 1.15–1.18 ms | 1.01 ms |
| Match Path `batch-113/report`, 2,000 directories | 100 | 118–120 ms | 90–91 ms |
| Match Path `batch-113/report`, 10,000 directories | 20 | 247–252 ms | 177–178 ms |

### Spotlight filename refresh

The timings above measure searches of Everywhere's own index. The optional
[Spotlight refresh](USER_GUIDE.md#refresh-filename-matches-with-spotlight) runs
separately and can add disk reads, index writes and a second search. Its cost
depends on Spotlight coverage and how many candidates need verification.

For the first page of an eligible search, `IndexService` waits 350 ms for typing
to settle. `SpotlightSearch` accepts a single group of positive filename terms
in a query of at most 255 UTF-8 bytes. It combines substring tests on
`kMDItemFSName` with AND. A one-shot `MDQuery` runs on a background queue scoped
to available, non-network index roots. The two-second timeout applies to the
query itself. The 64-result limit applies before filtering and deduplication.

Everywhere reads only `kMDItemPath` from each hit, checks the resolved path
against the configured roots and exclusions, and rechecks the filename.
`FileChangeReconciler` reads current metadata from disk for regular files with
an indexed parent. It skips missing paths without deleting rows, scanning
folders or advancing the FSEvents cursor. If it inserts or updates rows,
`indexRevision` triggers a normal search so sorting, totals and paging all
come from the same index. Spotlight supplies no separate result list.

#### Spotlight on versus off, December 2026

**Leave Spotlight refresh off for routine use.** The initial results arrived
at nearly the same speed either way. Once typing stopped, some queries caused
substantial background CPU use in macOS. The main benefit was seeing changes
sooner during bursts of file activity.

An optimized Swift harness on an Apple M1 running macOS 27.2.1 used the
production search model, index service, FSEvents and native Spotlight. The
overhead test used two isolated, warm indexes with 104 real files, their root
and 100,000 additional synthetic file rows each. It alternated which setting
went first. Timing started before setting the query text and ended when the
model marked results current, before drawing the table.

| Rapid query changes, 300 pairs | Off | On |
| --- | ---: | ---: |
| Median time to first results | 1.27 ms | 1.31 ms |
| 95th percentile | 2.05 ms | 2.19 ms |

During rapid changes each model received new text about every 40 ms, well
inside the 350 ms delay. No Spotlight lookup completed during these trials.
For settled searches we kept each query open for about 1.5 seconds per side,
with Live Updates on and no file changes. Across 72 pairs, median time to
first results was 1.40 ms off and 1.33 ms on.

The following medians cover 12 pairs per row using plain alphanumeric terms.
CPU columns show the median of each pair's on-minus-off difference. Lookup
time excludes the initial 350 ms delay and subsequent file checks.

| Spotlight candidates | Native lookup | Extra app CPU | Extra macOS metadata CPU |
| --- | ---: | ---: | ---: |
| 0 | 346 ms | 1.7 ms | 1.54 s |
| 1 | 342 ms | 2.3 ms | 1.55 s |
| 64 of 96 matches | 9 ms | 8.8 ms | Below measurement resolution |

The harness measured its own CPU with `getrusage` and sampled the combined CPU
time of `mds` and `mds_stores` with `ps` at 10 ms resolution. These system-wide
counters include unrelated work and exclude other workers. CPU time can exceed
elapsed time when several cores work at once. Spotlight's result cap limits
verification work in Everywhere, but a lookup returning nothing can still be
expensive. Verifying 64 unchanged paths took a median 8.08 ms.

The other 36 pairs used punctuation. In all 12 single-file cases, a fragment
ending in a period such as `ewreceipt-61.` matched the local filename while
Spotlight returned nothing. A separate `mdfind` check on the same folder
found the file with `ewreceipt-61` and `ewreceipt-61.txt` but missed it with
`ewreceipt-61.`.

With Live Updates deliberately disabled, eight additional plain queries
each corrected one stale file size. The updated result arrived a median
858 ms after typing, including the second search. The control retained the
old size. Eight more queries ending in a period left the old size on both sides.

#### Does Spotlight find files that Live Updates misses?

**Live Updates caught all 294 changes on its own.** Spotlight updated 148 of
them sooner, including 24 of 98 newly created files. The benefit was largest
while changes were arriving in bursts.

| Change | Files tested | Earlier with Spotlight | Live-only misses after 20 s |
| --- | ---: | ---: | ---: |
| New filename | 98 | 24 | 0 |
| Changed file size | 98 | 62 | 0 |
| Renamed file, new name | 98 | 62 | 0 |

Two independent indexes watched the same local folder with Live Updates on.
One also ran real Spotlight queries. We timed index revisions from the end of
each write batch, checked the expected name and size, and counted an early
update only when the Spotlight reconciler actually wrote it before the control
index caught up. Both indexes contained exactly the expected 294 test files at
the final check, more than 20 seconds after the last change.

Six single-file changes followed quiet periods of at least nine seconds.
Spotlight wrote four first, two by less than 3 ms. During 24 successive batches
of 12 changes, it got ahead in 12 batches, by a median **1.66 seconds** in those
12. Live Updates alone took up to 9.15 seconds. Its batching delay increases
under sustained activity.

Every batch had a targeted search, immediately for single files and after
roughly zero, one or 2.5 seconds for bursts. Files in each batch shared a term
and appeared together. This deliberately busy workload favors Spotlight.
It can't tell us how often Live Updates misses files in everyday use. Only
files matching a search can benefit.

### Packed metadata filters, December 2026

For plain ASCII filenames with alphanumeric extensions, the cache decodes just
the suffix. Other names use Foundation's path extension rules. Metadata-only
queries that include every kind and hidden item skip the initial name scan.

A separate release XCTest used 250 folders of 400 files, with 2% Unicode names
and extensions cycling through PDF, pdf, log, Swift, png, html, gz and TXT.
The cache was loaded with no prepared sort. Each measurement is the median of
seven runs after a warm-up and includes exact counting, Name ordering and the
first 200 result paths. All 12 queries compared had matching totals and ordered
first-page ID hashes.

| Query | Matches | Before | After |
| --- | ---: | ---: | ---: |
| `ext:pdf` | 25,000 | 53.19 ms | 11.27 ms |
| `type:code` | 25,000 | 52.41 ms | 11.46 ms |
| `report ext:pdf` | 24,500 | 48.45 ms | 11.51 ms |
| `size:>100B` | 74,750 | 7.83 ms | 5.55 ms |

The plain `report` query measured 4.79 ms before and 4.85 ms after.

### Incremental filename-cache updates, December 2026

A temporary bitmap marks old positions once for all affected sort orders. New
IDs above the existing range append directly to the ID order. During a merge,
the cache can copy 1,024 consecutive positions at a time when they all precede
the next changed row. The bitmap uses one bit per row when needed. Synchronizing
an unchanged set of index roots preserves the cache and its incremental updates.

A release harness timed only `FilenameIndex.apply` on 100,000 files named
`project-<number>.txt` in one directory with ascending Name, Size and Modified
orders ready. Times are the sixth smallest of ten runs after a warm-up. They
exclude database writes, lookup of changed rows, searches and UI updates.

| Change | Before | After |
| --- | ---: | ---: |
| One size and modification date update | 4.55 ms | 0.47 ms |
| 64 updates | 6.56 ms | 1.42 ms |
| 16 appends | 4.81 ms | 0.70 ms |
| 64 updates plus 16 appends | 14.19 ms | 3.77 ms |

### Directory ranks for Path sorting, December 2026

The temporary directory index used to copy a list of all ancestor IDs into each
node. Each node now stores its parent, depth and one jump to an ancestor. Two
consecutive jumps of equal length combine into a longer jump for the next child.
This lets comparisons skip shared components while keeping storage proportional
to the directory count and name bytes. ASCII comparisons read the original names
as UTF-8. Unicode comparisons still use Foundation on temporarily assembled paths.

A disposable optimized Swift harness on an Apple M1 compared the code at
`c410b04` with the new version. It added directories named `d0`, `d1`, and so
on under an empty-name root in parent-first order. Times are medians of 11 runs
after one warm-up, alternating which version ran first.

| Layout | Directories | Build before | Build after | Storage before | Storage after |
| --- | ---: | ---: | ---: | ---: | ---: |
| Chain | 128 | 0.43 ms | 0.05 ms | 113,586 B | 12,842 B |
| Chain | 256 | 1.04 ms | 0.10 ms | 418,738 B | 25,938 B |
| Chain | 2,048 | 21.23 ms | 0.78 ms | 24,762,314 B | 209,770 B |
| Siblings | 2,048 | 9.86 ms | 1.45 ms | 291,738 B | 209,770 B |
| Four children per parent | 8,192 | 45.35 ms | 6.72 ms | 1,560,794 B | 793,450 B |

Storage estimates cover the retained directory index, excluding temporary
allocations and the rest of the process. Timings cover only rank construction.
The harness also checked that 10,000 path comparisons per layout and size
agreed with the baseline. These synthetic ASCII timings exclude SQLite, sorting
the files and drawing results.

### Regex paging and remaining work

Four unchanged 64-row pages over 256 distinct eligible filenames, plus repeated
sort changes, now perform exactly 256 regex evaluations in total. Completed regex
candidates share the existing single-query cache. Empty matches are reusable too.
Changed filters, queries or index contents invalidate reuse, and cancellation
cannot publish partial candidates.

Affected cached sort orders still require a linear pass for some small patches.
Change-journal overflow and ancestor lookup during deep event storms need
larger controlled profiles. Cancellation
budgets limit work between rows, not time spent inside one pathological Foundation
regex match or Unicode wildcard fallback. Such adversarial timing experiments must
remain bounded and process-isolated rather than risk hanging normal XCTest.
