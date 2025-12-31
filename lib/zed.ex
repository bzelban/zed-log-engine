defmodule Zed do
  @moduledoc """
  ZED Storage Engine - Elixir-first append-only storage.

  ## Overview

  ZED is a single-writer, high-throughput, ACID-compliant storage engine
  designed for Elixir/BEAM applications.

  ## Components

  - `Zed.Engine` - Write engine (GenServer)
  - `Zed.Reader` - Read path (uses snapshots)
  - `Zed.Snapshot` - Immutable index snapshots
  - `Zed.Recovery` - Crash recovery

  ## Quick Start

      # Start Zed Engine
      {:ok, _pid} = Zed.Engine.start_link(data_dir: "data")

      # Write data
      :ok = Zed.Engine.put("key1", "value1")
      :ok = Zed.Engine.put("key2", "value2")

      # Get snapshot for reading
      {:ok, snapshot} = Zed.Engine.get_snapshot()

      # Read data
      {:ok, value} = Zed.Reader.get(snapshot, "key1", data_dir: "data")

      # Delete data
      :ok = Zed.Engine.delete("key1")

  ## Disk Format

  - Segment files: `segment_XXXXX.zed`
  - Snapshot files: `snapshot_XXXXX.zed.idx`
  - 32-byte file header
  - 13-byte record header + key + value

  ## Architecture

  - Single writer (Zed Engine)
  - Multiple readers (via snapshots)
  - Append-only segments
  - Automatic segment rotation
  - Crash recovery with CRC validation
  """

  @doc """
  Convenience function to start Zed Engine with default options.
  """
  defdelegate start_link(opts), to: Zed.Engine

  @doc """
  Writes a key-value pair.
  """
  defdelegate put(key, value), to: Zed.Engine

  @doc """
  Deletes a key.
  """
  defdelegate delete(key), to: Zed.Engine

  @doc """
  Gets the current snapshot.
  """
  defdelegate get_snapshot(), to: Zed.Engine

  @doc """
  Creates a new snapshot.
  """
  defdelegate snapshot(), to: Zed.Engine
end
