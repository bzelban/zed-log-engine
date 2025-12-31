# Building a Storage Engine from Scratch in Elixir

## Part 1: The Zed Engine — Write Engine

*A deep dive into building ZED, an append-only storage engine designed for the BEAM.*

---

## Why Build a Storage Engine?

Every database you've ever used sits on top of a storage engine. PostgreSQL has its heap tables, SQLite has B-trees, and RocksDB pioneered LSM-trees. But what if you need something tailored for Elixir's concurrency model?

Zed Log Engine is my answer: a **single-writer, append-only storage engine** built from the ground up for BEAM applications. In this first part, I'll implement **Zed Engine** — the write engine that forms the heart of the system.

---

## The Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                      Zed Engine                             │
│                   (GenServer - Write Engine)                │
├─────────────────────────────────────────────────────────────┤
│                                                             │
│   ┌──────────────┐    ┌──────────────┐    ┌─────────────┐   │
│   │   Segment    │    │    Index     │    │  Snapshot   │   │
│   │   Manager    │    │   (Memory)   │    │ (Immutable) │   │
│   └──────┬───────┘    └──────┬───────┘    └──────┬──────┘   │
│          │                   │                   │          │
│   ┌──────▼───────────────────▼──────┐    ┌──────▼──────┐    │
│   │       .zed files (disk)         │    │  .zed.idx   │    │
│   └─────────────────────────────────┘    └─────────────┘    │
│                                                             │
└─────────────────────────────────────────────────────────────┘
```

The design is intentionally simple:

- **Single Writer**: One GenServer handles all writes. No locks, no coordination.
- **Append-Only**: Data is never modified in place. Deletions are recorded as tombstones.
- **Snapshot Reads**: Readers use immutable snapshots, allowing parallel reads without blocking writes.

---

## The Disk Format

### File Header (32 bytes)

Every segment file starts with a header. This is my contract with the future — version numbers and reserved space for evolution.

```
┌────────┬─────────────────┬────────────────┬──────────────┬───────┬──────────┐
│ magic  │ format_version  │  header_size   │  created_at  │ flags │ reserved │
│ 4 bytes│     2 bytes     │    2 bytes     │   8 bytes    │  4B   │   12B    │
└────────┴─────────────────┴────────────────┴──────────────┴───────┴──────────┘
```

```elixir
def encode(created_at) when is_integer(created_at) do
  magic = @magic           # "ZED1"
  format_version = @format_version  # 1
  header_size = @header_size        # 32

  <<
    magic::binary,
    format_version::unsigned-big-integer-size(16),
    header_size::unsigned-big-integer-size(16),
    created_at::unsigned-big-integer-size(64),
    0::unsigned-big-integer-size(32),    # flags
    0::unsigned-big-integer-size(96)     # reserved
  >>
end
```

The magic bytes `ZED1` let me quickly identify my files. The `header_size` field is key — it tells future versions of the engine where the first record begins, even if I expand the header.

### Record Format (13 bytes + data)

Each record carries its own validation:

```
┌──────────────┬─────────────────┬───────┬──────────┬────────────┬───────┐
│ record_magic │ record_version  │ flags │ key_size │ value_size │ crc32 │
│    1 byte    │     1 byte      │  1B   │  2 bytes │   4 bytes  │  4B   │
└──────────────┴─────────────────┴───────┴──────────┴────────────┴───────┘
       │
       └─── 0xDB: A distinctive byte that helps detect corruption
```

The `0xDB` magic byte isn't random. At the binary level, it's `11011011` — a pattern unlikely to appear by chance in corrupted data. Combined with the CRC32 checksum, I can detect and truncate corrupted records during recovery.

```elixir
def encode(type, key, value) when is_binary(key) do
  value = value || <<>>
  key_size = byte_size(key)
  value_size = byte_size(value)
  flags = type_to_flag(type)
  crc = :erlang.crc32(key <> value)

  <<
    0xDB::8,                              # record magic
    1::8,                                 # version
    flags::8,                             # PUT=0x01, DELETE=0x02
    key_size::unsigned-big-16,
    value_size::unsigned-big-32,
    crc::unsigned-big-32,
    key::binary,
    value::binary
  >>
end
```

---

## The Write Path

When a write comes in, the flow is straightforward:

```
PUT("user:1", "Alice")
        │
        ▼
┌───────────────────┐
│ Encode as record  │ ──► 24 bytes (13 header + 6 key + 5 value)
└───────────────────┘
        │
        ▼
┌───────────────────┐
│ Append to segment │ ──► Writes at current offset
└───────────────────┘
        │
        ▼
┌───────────────────┐
│ Sync to disk      │ ──► fsync() ensures durability
└───────────────────┘
        │
        ▼
┌───────────────────┐
│ Update index      │ ──► "user:1" => {segment:1, offset:32, size:24}
└───────────────────┘
        │
        ▼
       :ok
```

The index is a simple map: `key => {segment_id, offset, size}`. With this, I can locate any value with a single disk seek.

```elixir
defp do_write(state, type, key, value) do
  record_binary = Record.encode(type, key, value)
  record_size = byte_size(record_binary)

  # Rotate segment if needed
  state = maybe_rotate_segment(state, record_size)

  # Append and sync
  {:ok, new_segment, offset} = Segment.append(state.current_segment, record_binary)
  :ok = Segment.sync(new_segment)

  # Update index
  new_index = case type do
    :delete -> Index.delete(state.index, key)
    _ -> Index.put(state.index, key, new_segment.id, offset, record_size)
  end

  {:ok, %{state | current_segment: new_segment, index: new_index}}
end
```

---

## Segment Rotation

When a segment exceeds its size limit (default: 128MB), I rotate:

```
segment_00001.zed  (128MB, closed)
segment_00002.zed  (in progress)
```

The new segment gets a fresh header, and writes continue seamlessly. Old segments become immutable — a property I'll exploit for compaction in future parts.

```elixir
defp maybe_rotate_segment(state, record_size) do
  if Segment.needs_rotation?(state.current_segment, record_size) do
    Logger.info("Rotating segment #{state.current_segment.id}")
    
    Segment.sync(state.current_segment)
    Segment.close(state.current_segment)
    
    new_id = state.current_segment.id + 1
    {:ok, new_segment} = Segment.create(state.data_dir, new_id)
    
    %{state | current_segment: new_segment}
  else
    state
  end
end
```

---

## Crash Recovery

What happens when the process crashes mid-write? The recovery algorithm is simple but robust:

```
1. Read segment header
2. Position at first record (offset = header_size)
3. For each record:
   a. Read header (13 bytes)
   b. Read body (key + value)
   c. Validate CRC32
   d. If valid: add to index
   e. If invalid: truncate file here, stop
4. Index is now rebuilt
```

The key insight: **at most one record can be corrupted** — the one being written during the crash. By truncating at the first invalid record, I maintain consistency.

```elixir
defp do_scan_records(file, segment_id, offset, index) do
  case :file.read(file, 13) do
    {:ok, header_binary} when byte_size(header_binary) == 13 ->
      case parse_and_validate(header_binary, file) do
        {:ok, record, record_size} ->
          new_index = update_index(index, record, segment_id, offset, record_size)
          do_scan_records(file, segment_id, offset + record_size, new_index)
        
        {:error, :crc_mismatch} ->
          truncate_at(file, offset)
          {:error, :truncated, index}
      end
    
    :eof ->
      {:ok, index}  # Normal termination
  end
end
```

---

## Seeing It in Action

Let's trace through a real session:

```elixir
# Start the engine
{:ok, _} = Zed.Engine.start_link(data_dir: "data")

# Write some data
:ok = Zed.Engine.put("user:1", "Alice")
:ok = Zed.Engine.put("user:2", "Bob")
:ok = Zed.Engine.put("user:3", "Charlie")

# Get a snapshot for reading
{:ok, snapshot} = Zed.Engine.get_snapshot()

# Read values
{:ok, "Alice"} = Zed.Reader.get(snapshot, "user:1", data_dir: "data")

# Delete and verify
:ok = Zed.Engine.delete("user:2")
{:ok, snapshot2} = Zed.Engine.get_snapshot()
:not_found = Zed.Reader.get(snapshot2, "user:2", data_dir: "data")
```

And on disk? Here's the actual hexdump:

```
00000000  5a 45 44 31 00 01 00 20  00 00 01 9b 72 13 ab 67  |ZED1... ....r..g|
00000010  00 00 00 00 00 00 00 00  00 00 00 00 00 00 00 00  |................|
00000020  db 01 01 00 06 00 00 00  05 e2 55 69 8a 75 73 65  |..........Ui.use|
00000030  72 3a 31 41 6c 69 63 65  db 01 01 00 06 00 00 00  |r:1Alice........|
00000040  03 62 f2 75 70 75 73 65  72 3a 32 42 6f 62 db 01  |.b.upuser:2Bob..|
00000050  01 00 06 00 00 00 07 a4  13 08 58 75 73 65 72 3a  |..........Xuser:|
00000060  33 43 68 61 72 6c 69 65  db 01 02 00 06 00 00 00  |3Charlie........|
00000070  00 e2 ac 93 38 75 73 65  72 3a 32                 |....8user:2|
```

You can see:
- **"ZED1"** header at offset 0
- **"user:1" → "Alice"** starting at offset 0x20
- **DELETE "user:2"** at offset 0x68 (flags = 0x02, value_size = 0)

---

## What I Built

| Component | Lines of Code | Purpose |
|-----------|---------------|---------|
| `Zed.Header` | 110 | 32-byte header encode/decode |
| `Zed.Record` | 170 | Record format with CRC32 |
| `Zed.Index` | 65 | In-memory key→location map |
| `Zed.Segment` | 180 | File management & rotation |
| `Zed.Snapshot` | 150 | Immutable index copies |
| `Zed.Recovery` | 255 | Crash recovery & validation |
| `Zed.Reader` | 80 | Snapshot-based reads |
| `Zed.Engine` | 280 | GenServer orchestration |

**Total: ~1,300 lines** for a production-ready write engine with:
- ✅ ACID durability (fsync after each write)
- ✅ Crash recovery with CRC validation
- ✅ Lock-free parallel reads via snapshots
- ✅ Automatic segment rotation
- ✅ 63 tests, 0 failures

---

## What's Next?

In **Part 2**, we'll implement the **Pipe** — a FIFO queue that buffers write requests, enabling batching and back-pressure. This unlocks the path to higher throughput.

In **Part 3**, we tackle **Compaction** — merging old segments to reclaim space from deleted keys and reduce read amplification.

---

*The complete source code is available in the `zed-log-engine` repository. All code is MIT licensed.*
