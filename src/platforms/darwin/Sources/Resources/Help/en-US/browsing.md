# Browsing, Search, and View Options

## Search

<table>
<tr><th>Location</th><th>Query scope</th><th>Hits</th></tr>
<tr><td><b>Browse</b> search field</td><td>The listing of the current archive</td><td>The matcher scores every <b>listed</b> entry and keeps rows at or above its floor.</td></tr>
<tr><td>Search card on the workbench</td><td>Archives you have browsed at least once</td><td>The entry index decides which rows hit; relevance decides their order.</td></tr>
<tr><td>Spotlight search field</td><td>Menu commands, recent archives, and entries in the current archive</td><td>One matcher scores them; scope selection narrows the scored set.</td></tr>
<tr><td>Settings search field</td><td>Rows in the current scope and in panes shown by this build</td><td>Matching applies to those rows.</td></tr>
<tr><td>Help search field</td><td>The manual</td><td>The manual's index.</td></tr>
</table>

### Browse search field

"View Options > Search Matching" decides how input is read:

- "Automatic": an exact match when the UTF-8 form is shorter than four bytes, and a typo-tolerant match otherwise.
- "Contains": the entry must contain a continuous run of text.
- "Fuzzy": word starts and uppercase boundaries score higher, so scattered hits can still rank.

Scoring uses names after deduplication and is cached by query and listing version; at 256 names, scoring runs in parallel and merges by order.

### Search card

Each **List** replaces the archive's index rows in one transaction. The card searches archives you have browsed at least once. It requests at most 100 hits, returned by archive and path, and shows the 50 highest-scoring rows. "View Options > Entry Search Scope" chooses between indexed archives and recent archives; clicking a hit opens its archive in **Browse**.

When an archive disappears from disk, its hits are discarded before the result cap is applied. When archive contents change, rows stay until the next **List**.

The query accepts filters besides keywords:

- `ext:png;jpg` keeps extensions; `type:image` keeps a category (image, audio, movie, text, doc, code, archive, spreadsheet, presentation, pdf, app, font); `file:` and `folder:` keep a kind.
- `size:>1m`, `size:1m..10m`, or `size:large` keeps a size band. Units accepted: `b`, `k`, `kb`, `kib`, `m`, `mb`, `mib`, `g`, `gb`, `gib`, `t`, and `p`; a bare number means "at least".
- `dm:today` or `dm:2024-01-01..2024-03-31` keeps a date band; a day, a comparison, and `yesterday`, `thisweek`, `lastweek`, `thismonth`, `lastmonth`, `thisyear`, `lastyear`, `pastweek`, `pastmonth`, and `pastyear` are accepted.
- `*` and `?` are in-word wildcards; quotes keep text literal: `"*.rs"` finds a file named `*.rs`, while `*.rs` finds Rust source files.
- `!word` excludes, `|` takes either side, and parentheses group. Precedence is `!` first, `|` next, and adjacent keywords as AND; for example, `foo bar|baz` means `foo AND (bar OR baz)`.
- When a container declares no size or modification time, the corresponding constraint is false. For example, `!size:>1m` does not exclude that entry.

### Spotlight

Press ⇧⌘P to open the panel. Commands the menu would refuse do not appear; recent archives are ordered by most recent open; with no archive open, the panel shows no entries. Press ⌃1 through ⌃4 to search everything, commands, recent archives, and the current archive; ↑ and ↓ move the selection, Return activates it, and Esc closes the panel.

Commands run as they do from the menu; an archive row opens that archive; an entry row selects the entry in the browser and expands its folder if needed.

### Relevance

"Settings > General > Relevance" holds the four values the matcher reads:

- "Path depth": Ignore, Slight, Moderate, or Strong. An entry loses score for each level below the archive root; ordering does not change the set the index has decided.
- "Typo tolerance": None, One edit, Two edits, or Three edits. The maximum edit distance between the entry and the query.
- "Match strictness": Lenient, Standard, or Strict. The score floor an entry must reach.
- "Scoring emphasis": Balanced, Contiguous runs, Early hits, or Word starts. What the score rewards.

In general, these values decide both whether an entry appears and its order; the exception is the search card, where the index has already decided the set and these values decide only order.

## Preview

"View Options > Show Preview" opens a trailing pane; drag the divider to change its width. Space opens the shared system preview panel, which floats above all windows; ↑ and ↓ move the browser selection, and Space or Esc closes the panel.

Folders, symbolic links, empty entries, entries above the preview size limit, and encrypted entries without a password cannot be previewed.

## Keyboard shortcuts

<table>
<tr><th>Remappable commands</th><th>Shortcut</th></tr>
<tr><td>Archive</td><td>⇧⌘N</td></tr>
<tr><td>Unarchive</td><td>⌘E</td></tr>
<tr><td>Compress</td><td>⇧⌘C</td></tr>
<tr><td>Decompress</td><td>⌘D</td></tr>
<tr><td><b>Browse</b></td><td>⇧⌘B</td></tr>
<tr><td>Mount</td><td>⇧⌘M</td></tr>
<tr><td>Show</td><td>⌘N</td></tr>
<tr><td>Run</td><td>⌘R</td></tr>
<tr><td>Cancel</td><td>⌘.</td></tr>
<tr><td>Toolbar</td><td>⌘⌥T</td></tr>
<tr><td>Show Hidden Files</td><td>⇧⌘.</td></tr>
<tr><td>Show Path Bar</td><td>⌘⌥P</td></tr>
<tr><td>Check</td><td>⇧⌘K</td></tr>
<tr><td>Live Log</td><td>⇧⌘L</td></tr>
<tr><td>Spotlight</td><td>⇧⌘P</td></tr>
</table>

<table>
<tr><th>Fixed commands</th><th>Shortcut</th></tr>
<tr><td>Settings</td><td>⌘,</td></tr>
<tr><td>View Options</td><td>⌘J</td></tr>
<tr><td>Preview panel</td><td>Space</td></tr>
<tr><td>List / Icon / Column / Outline view</td><td>⌘1 / ⌘2 / ⌘3 / ⌘4</td></tr>
<tr><td>Enter Full Screen</td><td>⌃⌘F</td></tr>
<tr><td>Minimize</td><td>⌘M</td></tr>
</table>

Remap in "Settings > Shortcuts".

## View Options

**Browse** an archive and choose View > View Options (⌘J).

The step is generated by dividing the span by sixteen and rounding to a tidy number; narrowing the span does not change click positions. Defaults, steps, and ranges for bounded rows:

<table>
<tr><th>Row</th><th>Default</th><th>Step</th><th>Range</th></tr>
<tr><td>Icon size</td><td>64 pt</td><td>8 pt</td><td>32 to 256 pt</td></tr>
<tr><td>Column view minimum column width</td><td>160 pt</td><td>10 pt</td><td>80 to 600 pt</td></tr>
<tr><td>Outline indentation per level</td><td>16 pt</td><td>2 pt</td><td>0 to 64 pt</td></tr>
<tr><td>Default expansion depth</td><td>1 level</td><td>1 level</td><td>0 to 64 levels</td></tr>
<tr><td>Hidden item dimming</td><td>70%</td><td>—</td><td>20% to 100%</td></tr>
</table>

List view column widths: 40 to 1,200 pt; default widths are Name 280 pt, Size 100 pt, Kind 120 pt, Date Modified 180 pt, and Stored Size 120 pt.
