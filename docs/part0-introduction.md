# Zed Log Engine: Building a Storage Engine for High Load Systems

## Part 0: Why Elixir? Why Now?

*The journey of building a database from scratch, designed for systems that never sleep.*

---

## The Breaking Point

It's 3 AM. Your PostgreSQL replica is struggling. The write-ahead log is growing faster than it can be processed. Your connection pool is exhausted. Kubernetes is spinning up more pods, but each new instance adds more connections, making things worse.

Sound familiar?

This is the reality of high-load systems. Millions of events per minute. Hundreds of thousands of concurrent users. And a database that was designed in an era when "scale" meant a bigger server.

---

## Why Another Database?

Let me be clear: I'm not replacing PostgreSQL. Or MySQL. Or MongoDB. 

But there's a class of problems where traditional databases struggle:

| Scenario | Traditional DB Pain |
|----------|---------------------|
| High-frequency event logging | Write amplification kills SSDs |
| Real-time analytics pipelines | Locking destroys throughput |
| Append-heavy workloads | B-tree fragmentation over time |
| Millions of tiny writes | Connection overhead dominates |

For these specific workloads, I need something different.

---

## The Elixir Advantage

Why Elixir? Because the BEAM VM was built for exactly this kind of problem.

### Massive Concurrency, Minimal Cost

```elixir
# Spawn 1 million lightweight processes
for i <- 1..1_000_000 do
  spawn(fn -> :timer.sleep(:infinity) end)
end

# Memory used: ~1.5 GB (about 1.5 KB per process)
```

Compare this to threads in Java or Go. Each BEAM process is ~2KB. You can have millions of them without breaking a sweat.

### Fault Isolation

```elixir
# One process crashes, others continue
children = [
  {Zed.Writer, []},
  {Zed.Compactor, []},
  {Zed.SnapshotManager, []}
]

Supervisor.start_link(children, strategy: :one_for_one)
```

A bug in compaction doesn't take down your write path. This isn't just nice-to-have — it's essential for databases that run 24/7.

### Binary Pattern Matching

```elixir
# Parsing a database record header? One line.
<<
  magic::binary-size(4),
  version::unsigned-big-16,
  key_size::unsigned-big-16,
  value_size::unsigned-big-32,
  crc::unsigned-big-32,
  rest::binary
>> = binary
```

No manual byte offset calculations. No buffer overflows. The compiler catches format errors at compile time.

### Soft Real-time Guarantees

The BEAM's preemptive scheduler ensures no single process can starve others. Long-running compaction won't block your critical write path. This is what "soft real-time" means — predictable latency under load.

---

## The ZedDB Architecture

Here's what I'm building:

```
┌─────────────────────────────────────────────────────────────────┐
│                       Zed Log Engine                            │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│   ┌──────────────┐    ┌──────────────┐    ┌──────────────┐     │
│   │   Pro A/B    │    │     Pipe     │    │  Zed Engine  │     │
│   │  (Routing)   │───▶│   (Queue)    │───▶│   (Writer)   │     │
│   └──────────────┘    └──────────────┘    └──────┬───────┘     │
│                                                  │              │
│   ┌──────────────┐                        ┌──────▼───────┐     │
│   │    Req B     │◀───────────────────────│  Snapshots   │     │
│   │  (Readers)   │                        │  (Immutable) │     │
│   └──────────────┘                        └──────────────┘     │
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

### The Components

| Component | Role |
|-----------|------|
| **Pro A/B** | Request classification — is this a read or write? |
| **Pipe** | FIFO queue for write requests, enables batching |
| **Zed Engine** | Single-writer storage engine, append-only |
| **Snapshots** | Immutable views for lock-free reads |
| **Req B** | Read workers, fully parallel |

The key insight: **reads and writes are completely isolated**. Writers append to disk while readers work from immutable snapshots. No locks. No coordination latency.

---

## Design Principles

### 1. Single Writer

```
❌ Multiple writers = coordination = latency
✅ Single writer = no locks = predictable throughput
```

All writes flow through one process. This sounds like a bottleneck, but with BEAM's efficient message passing and batching in the Pipe, I can sustain 100k+ writes per second.

### 2. Append-Only

```
❌ Update in place = random I/O = SSD wear
✅ Append only = sequential I/O = optimal performance
```

SSDs and HDDs both love sequential writes. By never modifying data in place, I maximize I/O efficiency. Deletes are recorded as tombstones.

### 3. Snapshot Isolation

```
❌ Lock the database for consistent reads
✅ Take a snapshot, read without blocking anyone
```

When a reader wants data, it gets an immutable snapshot. The writer keeps writing. Neither blocks the other.

### 4. Crash-Only Design

```
❌ Complex shutdown procedures
✅ Pull the power cord — we'll recover in milliseconds
```

Every record has a CRC32 checksum. On recovery, I validate and truncate any corrupted data. No fsck-style repair processes.

---

## Performance Goals

For the MVP, I'm targeting:

| Metric | Target |
|--------|--------|
| Write throughput | ≥ 100k ops/sec |
| Write latency (p95) | < 10ms |
| Read latency (p95) | < 5ms |
| Snapshot creation | < 100ms (100k keys) |
| Recovery time | < 1 second |

These aren't arbitrary numbers. They represent what's needed for real-time event logging, IoT telemetry, and activity streams.

---

## What We're NOT Building (Yet)

To ship something useful, I must limit scope:

| Feature | Status |
|---------|--------|
| Compaction | Part 3 |
| Replication | Future |
| Distributed consensus | Future |
| SQL query layer | Out of scope |
| TTL / expiry | Future |

This is an embedded storage engine, not a distributed database. Think LevelDB or RocksDB, not CockroachDB.

---

## The Road Ahead

This series will build Zed Log Engine piece by piece:

| Part | Topic |
|------|-------|
| **Part 0** | Why Elixir? Why Now? *(you are here)* |
| **Part 1** | [The Zed Engine — Write Engine](./part1-the-zed-engine.md) |
| **Part 2** | The Pipe — Batching & Flow Control |
| **Part 3** | Compaction — Reclaiming Space |
| **Part 4** | Benchmarks & Production Hardening |

Each part will include:
- Design decisions and trade-offs
- Complete, tested Elixir code
- Binary format specifications
- Performance analysis

---

## Let's Build

> "The best way to understand something is to build it from scratch."

Databases are not magic. They're careful engineering — understanding trade-offs between durability, performance, and complexity. By building one myself, I'll learn lessons that apply to every system I touch.

Ready? [Let's start with the Zed Engine →](./part1-the-zed-engine.md)

---

*Follow along as we build Zed Log Engine. All code is open source and MIT licensed.*
