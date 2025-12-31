defmodule Zed do
  @moduledoc """
  ZED Storage Engine - Elixir-first append-only storage.

  ## Overview

  ZED is a single-writer, high-throughput, ACID-compliant storage engine
  designed for Elixir/BEAM applications.

  ## Components

  - `Zed.CoreA` - Write engine (GenServer)
  - `Zed.Reader` - Read path (uses snapshots)
  - `Zed.Snapshot` - Immutable index snapshots
  - `Zed.Recovery` - Crash recovery

  ## Quick Start

      # Start Core A
      {:ok, _pid} = Zed.CoreA.start_link(data_dir: "data")

      # Write data
      :ok = Zed.CoreA.put("key1", "value1")
      :ok = Zed.CoreA.put("key2", "value2")

      # Get snapshot for reading
      {:ok, snapshot} = Zed.CoreA.get_snapshot()

      # Read data
      {:ok, value} = Zed.Reader.get(snapshot, "key1", data_dir: "data")

      # Delete data
      :ok = Zed.CoreA.delete("key1")

  ## Disk Format

  - Segment files: `segment_XXXXX.zed`
  - Snapshot files: `snapshot_XXXXX.zed.idx`
  - 32-byte file header
  - 13-byte record header + key + value

  ## Architecture

  - Single writer (Core A)
  - Multiple readers (via snapshots)
  - Append-only segments
  - Automatic segment rotation
  - Crash recovery with CRC validation
  """

  @doc """
  Convenience function to start Core A with default options.
  """
  defdelegate start_link(opts), to: Zed.CoreA

  @doc """
  Writes a key-value pair.
  """
  defdelegate put(key, value), to: Zed.CoreA

  @doc """
  Deletes a key.
  """
  defdelegate delete(key), to: Zed.CoreA

  @doc """
  Gets the current snapshot.
  """
  defdelegate get_snapshot(), to: Zed.CoreA

  @doc """
  Creates a new snapshot.
  """
  defdelegate snapshot(), to: Zed.CoreA
end
