# Formats

Containers and streams decide the operation set: a container can be **listed** and unarchived, and some containers can be archived or edited in place. Without a Paid subscription, RAR reading and 7z are unsupported.

<table>
<tr><th>Container</th><th>Notes</th></tr>
<tr><td>ZIP</td><td>Data descriptors can be streamed; the comment limit is 65,535 bytes. Encryption is ZipCrypto or AES-128/192/256; in-place editing requires no encryption.</td></tr>
<tr><td>TAR</td><td>Reads ustar, GNU longname, and pax headers; typeflags preserve file, directory, and symbolic link records. In-place editing requires no encryption.</td></tr>
<tr><td>TGZ / TBZ2 / TXZ / TZST</td><td>The outer layer is a stream and cannot be edited in place; unarchiving decodes the outer layer and reads TAR.</td></tr>
<tr><td>7z</td><td>Reading and writing require Paid. Headers may be plain, compressed, or encrypted; reading does not support encoded headers, external name streams, or additional streams. Encrypted entries do not support solid packing. BCJ filters support x86, PowerPC, IA-64, ARM, ARM Thumb, SPARC, ARM64, and RISC-V.</td></tr>
<tr><td>RAR / RAR5</td><td>Reading requires Paid. Password-protected RAR5 entries are supported; RAR4 encryption and encrypted headers are not. Each volume carries its own wrapper, so a volume set is traversed in part order. Password-protected volume sets are unsupported.</td></tr>
<tr><td>CPIO</td><td>Binary, odc, newc, and crc can be <b>listed</b> and unarchived; writing supports newc, crc, and an odc subset. There is no <b>browse</b> interface; entries are exposed to the unarchive path only.</td></tr>
<tr><td>XAR, WIM, SquashFS, Dwarfs</td><td>Can be <b>listed</b>, unarchived, and archived; <b>capabilities</b> depend on the container.</td></tr>
<tr><td>XIP</td><td>A XAR shell wraps a pbzx chunk stream whose payload is cpio; <b>list</b> the payload entries.</td></tr>
<tr><td>PKG</td><td>The Payload member of a XAR shell holds the package payload; detection uses the file name.</td></tr>
<tr><td>ISO 9660</td><td>Interprets directory records; Rock Ridge and Joliet metadata are not interpreted. Multi-extent files are unsupported.</td></tr>
<tr><td>APFS</td><td>Writes a new single-volume image.</td></tr>
</table>

Stream parameters change the bytes and therefore decide interoperability:

- GZIP: Header metadata writes name, Comment, modification time, Extra flags, Operating System, the text bit, header CRC, and Extra field.
- BZIP2: Decoding supports randomized blocks.
- XZ: Check Type, block size, and filters (delta or x86, PowerPC, IA-64, ARM, ARM Thumb, SPARC, ARM64, RISC-V BCJ); the LZMA parameter set.
- Zstandard: A dictionary file comes from training on a corpus before this run; seekable frames and their frame sizes.
- LZ4: Decoding supports legacy frames; Block Checksum and Content Checksum are checks at different layers.
- Deflate: Good, Nice, Lazy, Chain, Optimal, and strategy.
- BCJ2: Decompression only; Call, Jump, RC, and unpacked size.

## Volume sets

ZIP spanning sets and 7z byte-split sets are each merged into one archive before a reader runs. Opening one part therefore does not open a single archive; it restores the set to the single image the reader expects. A GNU TAR multi-volume set uses `M` headers to continue members cut at volume boundaries, and reading reassembles them. RAR5 <b>List</b> and unarchive in part order. A WIM split set continues across sibling parts.

## Derivatives

Derivative extensions map to containers: xpi, cbz, jar, apk, aar, ear, war, ipa → ZIP; cbr → RAR; cb7 → 7z; swm → WIM; sqfs → SquashFS.
