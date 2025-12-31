# ZED Storage Engine

Elixir/BEAM tabanlı, tek-writer, append-only storage engine.

## Özellikler

- **Tek Writer (Core A)**: Tüm yazmalar GenServer üzerinden FIFO sırayla işlenir
- **Append-Only Segments**: Değişmez segment dosyaları, 32-byte header
- **CRC32 Validation**: Her record için checksum kontrolü
- **Crash Recovery**: Yarım yazılmış record'lar truncate edilir, index rebuild edilir
- **Snapshot-Based Reads**: Yazmaları bloke etmeden paralel okuma

## Kurulum

```bash
mix deps.get
mix compile
```

## Kullanım

```elixir
# Core A başlat
{:ok, _pid} = Zed.CoreA.start_link(data_dir: "data")

# Veri yaz
:ok = Zed.CoreA.put("user:1", "Alice")
:ok = Zed.CoreA.put("user:2", "Bob")

# Snapshot al (read için)
{:ok, snapshot} = Zed.CoreA.get_snapshot()

# Veri oku
{:ok, value} = Zed.Reader.get(snapshot, "user:1", data_dir: "data")
# => {:ok, "Alice"}

# Veri sil
:ok = Zed.CoreA.delete("user:1")
```

## Disk Format

### Segment Dosyası (`segment_XXXXX.zed`)

```
[32-byte Header][Record 1][Record 2]...
```

**Header (32 bytes)**
| Alan | Byte | Açıklama |
|------|------|----------|
| magic | 4 | "ZED1" |
| format_version | 2 | uint16 |
| header_size | 2 | uint16 |
| created_at | 8 | Unix ms |
| flags | 4 | Reserved |
| reserved | 12 | Future |

**Record (13 bytes + key + value)**
| Alan | Byte |
|------|------|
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

## Mimari

```
┌─────────────────────────────────────────────────┐
│                   Core A                        │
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
