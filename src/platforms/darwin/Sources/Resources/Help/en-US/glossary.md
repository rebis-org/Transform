# Glossary

The **app** is built on the StdK **engine** (the libstd library). This section explains terms the engine defines and words that become **capabilities** in the **app**; it does not explain industry vocabulary.

## Kernel

- **Kernel**: the container's reading work (listing, in-place editing, merging multi-part volume sets, matching exclusion **rules**, and searching across archives).

## Engine

- **Engine** (StdK, the libstd library): byte work (encoding and decoding, resource limits, and integrity checks).

### Transports and commits

- **Envelope**. Submits a complete request and receives a complete response. Input is memory-mapped, and pages pass through the file cache.
- **Session**. Uses caller-held storage and drives the **engine** step by step so a codec does not stage the whole payload. Decoding: gzip, zlib, deflate, LZ4, and Brotli; encoding: gzip, zlib, and deflate. Falls back to **Envelope**.
- **Stream**. The **kernel** pulls bytes from the file through its streaming-source boundary, so **listing** an archive does not stage a complete file copy in the **app**. This transport is limited to archive **listing**.
- **Delivery mode**. "Default" selects **Verified** delivery for xz and zstd; other formats fall back to "Verified". **Verified** stages the complete output and commits after full checks.
- **Workspace**. Caller-provided memory that holds the transient allocations of one **engine** call.

### Other

- **Handshake**. At startup it **verifies** that the **engine** catalog's epoch number matches the number the caller was compiled against. On mismatch the caller refuses to run rather than falling back to legacy behavior. "Settings > Diagnostics > ABI Handshake" shows its state.
- **List**. The **kernel**'s enumeration operation. **List** is not **Browse**, the **app**'s interaction; the browser shows entries that have been **listed**.

## Configurations

**Prefab**. A named, editable, reusable configuration. It stores no password or **engine** policy.

**Preset**. A frozen **Prefab**.

## Rules

**Rule**. A named statement in the Rules pane: a syntax, a **polarity**, a **pattern**, and a target; the target is either "Paths" or "File types".

**Path rule**. Whether an operation touches a path: a positive **rule** excludes a match, and a negative **rule** cancels the exclusion.

**File-type rule**. Adds or removes a category read by `type:` for matching entry names.

**Atom**. A named **pattern** text fragment referenced as `${name}`.

**Sequence**. The ordered list of enabled **rules** evaluated against a path or name.

## Settings

**Good, Nice, Lazy, and Chain**. Deflate search controls: Good and Nice adjust match lengths; Lazy limits lazy matching; Chain limits the search chain length.

**Capability**, **Capabilities**, **Capability bit set**. Each bit of the bitmask corresponds to a limit: encoded size, decoded size, workspace capacity, and entry count. A bit of 1 enforces the limit; a bit of 0 does not, and the interface shows "Default".

**Workspace Growth Rounds**. After the initial workspace allocation, growth can occur in rounds, each adding a fixed increment: 0 rounds means no growth; 1 to 64 rounds add incrementally. Growth happens before the **engine** reports insufficient capacity, so the setting reduces calls that abort from workspace exhaustion.

**Mode**. The permission bits applied to unarchived files and directories.

**Seam**. The selection of an implementation for each **capability**.

**Provider**. Onprem: the project's own implementation. Offprem: the Zig standard library implementation. Vendor: the pinned vendor closure. System: the target system libraries.

**Portable Axis**. A boolean for each Onprem **capability**. When true, assembly, SIMD, and hardware extensions are unsupported.

**Executor**. A vtable component injected by the caller, selected like an allocator. The default is inline (the task runs before returning); threading follows std.Io.Threaded. The **engine** has no hidden runtime, thread pool, or global state.

**Lane Decoder**. The multi-buffer counterpart on the decode side: it runs in waves on the injected **Executor**, with `max_lanes` capped at 8. A wave is a full join, so resident work never exceeds the declared lane count.

**Machine**. The protocol state machine host shape. Events are delivered by the host and run toward grammar and primitive.

**Callback Source**. An input source that provides a stable byte snapshot for the whole call.

**Direct Span**. An input or output that satisfies the **Callback Source** stable-snapshot property: contiguous bytes in memory.

**Catalog**. Codec profiles, shown in "Settings > Diagnostics > Debug".
