# Zed Log Engine

Elixir/BEAM based, single-writer, append-only storage engine.

## Features

- **Single Writer (Zed Engine)**: All writes are processed via a GenServer in FIFO order.
- **Append-Only Segments**: Immutable segment files, 32-byte header.
- **CRC32 Validation**: Checksum verification for every record.
- **Crash Recovery**: Partially written records are truncated, index is rebuilt.
- **Snapshot-Based Reads**: Parallel reading without blocking writes.

## Installation

```bash
mix deps.get
mix compile
```

## Usage

```elixir
# Start Zed Engine
{:ok, _pid} = Zed.Engine.start_link(data_dir: "data")

# Write data
:ok = Zed.Engine.put("user:1", "Alice")
:ok = Zed.Engine.put("user:2", "Bob")

# Get snapshot (for reading)
{:ok, snapshot} = Zed.Engine.get_snapshot()

# Read data
{:ok, value} = Zed.Reader.get(snapshot, "user:1", data_dir: "data")
# => {:ok, "Alice"}

# Delete data
:ok = Zed.Engine.delete("user:1")
```

## Disk Format

### Segment File (`segment_XXXXX.zed`)

```
[32-byte Header][Record 1][Record 2]...
```

**Header (32 bytes)**
| Field | Byte | Description |
|-------|------|-------------|
| magic | 4 | "ZED1" |
| format_version | 2 | uint16 |
| header_size | 2 | uint16 |
| created_at | 8 | Unix ms |
| flags | 4 | Reserved |
| reserved | 12 | Future |

**Record (13 bytes + key + value)**
| Field | Byte |
|-------|------|
| record_magic | 1 (0xDB) |
| record_version | 1 |
| flags | 1 |
| key_size | 2 |
| value_size | 4 |
| crc32 | 4 |

## Test

```bash
mix test
```

## Architecture

```
┌─────────────────────────────────────────────────┐
│                  Zed Engine                     │
│            (GenServer - Write Engine)           │
├─────────────────────────────────────────────────┤
│  ┌─────────┐  ┌─────────┐  ┌─────────────────┐  │
│  │ Segment │  │  Index  │  │    Snapshot     │  │
│  │ Manager │  │ (Memory)│  │   (Immutable)   │  │
│  └────┬────┘  └────┬────┘  └────────┬────────┘  │
│       │            │                │           │
│  ┌────▼────────────▼────┐   ┌───────▼───────┐   │
│  │   .zed files (disk)  │   │  .zed.idx     │   │
│  └──────────────────────┘   └───────────────┘   │
└─────────────────────────────────────────────────┘
                    ▲
                    │ (Recovery on startup)
              ┌─────┴─────┐
              │  Recovery │
              └───────────┘
```

## License

MIT
