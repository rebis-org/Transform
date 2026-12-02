# Operations

## Sheet

<table>
<tr><th>Field</th><th><b>Rule</b></th></tr>
<tr><td>Source files</td><td>Archive accepts multiple sources; other operations do not.</td></tr>
<tr><td>Destination or Unarchive to</td><td>The capacity gauge turns yellow at 80 percent disk use and red at 95 percent or more.</td></tr>
<tr><td>Format or codec</td><td>Archive and Compress offer a picker; Unarchive shows the detected result; Decompress shows the read-only detected codec.</td></tr>
<tr><td><b>Rules</b></td><td>"Inherited from Settings" counts stored <b>rules</b>; "Additional rules for this run" applies to this run only.</td></tr>
<tr><td>Password parameters</td><td>Set a password, a KDF round limit, and a password lifetime. ZIP supports ZipCrypto and AES-128/192/256; 7z and RAR5 support AES-256. A blank password creates an unencrypted archive; the password is not stored in a <b>Prefab</b> or <b>Preset</b>.</td></tr>
<tr><td>Safety limit</td><td>Archive, Unarchive, and Decompress cap the output size: no limit, 100 MB, 1 GB, 4 GB, or a custom byte count.</td></tr>
<tr><td>Configuration</td><td><b>Prefab</b>; <b>Preset</b>.</td></tr>
<tr><td>Run</td><td>Closing the sheet does not stop the task. A paused task waits; a canceled task can run again.</td></tr>
</table>

The sheet reopens with the choice made when it closed; a configuration marked "Make Default" takes precedence.

### Other

- Zstd. "Train dictionary from corpus" trains before the first write and keeps the whole corpus in memory. Training learns repeated strings; the dictionary applies to this run, and the corpus should divide evenly by the sample size.
- TAR. When unarchiving, "Inherit quarantine attribute" and "Skip entries that need the password" are available. Backslash, empty directory, and **mode** handling during archiving are decided by the **Prefab**.
- Decoding. "Decode window", the Zstd dictionary file, PPMd unpacked size, Delta distance, BCJ filters, and Start offset are decided by the selected method.

## Layout

When an archive holds a top-level folder, unarchiving writes into the destination; otherwise, entries land in a folder named after the archive. "Strip path components" (0 to 64) removes that many leading components from each path before writing, so 1 removes the archive's top-level folder and 2 removes the folder below it.

Name conflicts follow the "Duplicate names" choice in the unarchive **Prefab**: append a counter (`name 2`, `name 3`, ...) or replace the existing folder. Unarchived files and folders receive the **Prefab**'s "File Mode" and "Directory Mode".

When an archive declares one path as both a file and a directory, the directory keeps the path and the file is written to a sibling name with a `(conflict N)` suffix.

## Symbolic links

Archiving follows the symbolic link policy of the unarchive **Prefab**: "Reject" stops at the link; "Skip" omits the link; "Archive as File" stores the file the link points to.

"Package descendants" decides whether archiving descends into packages and bundles.

## Encryption

ZIP, 7z, and RAR accept passwords. 7z can encode headers as plain, compressed, or encrypted; RAR supports encrypted headers.

Passwords are stored in the platform keychain under the class set in "Settings > General > Tasks".

## Atomicity

Output is staged beside the destination and committed with an atomic rename. Inheritance of quarantine metadata is limited by the sandbox.

## Checksums

The Check command reads one file and reports a digest.

<table>
<tr><th>Row</th><th>Length</th></tr>
<tr><td>CRC32</td><td>4 bytes</td></tr>
<tr><td>XXH64</td><td>8 bytes</td></tr>
<tr><td>SHA-256</td><td>32 bytes</td></tr>
<tr><td>HMAC-SHA-256</td><td>32 bytes</td></tr>
</table>

The HMAC key is not stored. When you paste a value into "Reference Checksum", the sheet selects the algorithm from the digest length and compares the value. It accepts hexadecimal values, an `0x` prefix, `sha256sum` lines, and BSD `SHA256 (file) = value` lines.

## Tasks

A task card shows the title, start time, progress, throughput, and estimated time remaining.

Start time: a clock time for today; a date and time for other days.

"Settings > General > Tasks" decides whether cancellation asks for confirmation and whether unfinished tasks resume at launch. Completion and Completed with Warnings are passive notifications; failure is active because it needs the reader's attention.

## Throughput chart

The HUD chart draws each segment's peak over the sampling window; an average flattens pauses, and a drop in the cumulative count marks a reset.

Chart resolution is set in "Settings > General > Progress".
