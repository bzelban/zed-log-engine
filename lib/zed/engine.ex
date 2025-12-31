defmodule Zed.Engine do
  @moduledoc """
  Zed Engine - The Write Engine for ZED Storage.

  Zed Engine is a GenServer that:
  - Receives write commands from Pipe (FIFO order)
  - Appends records to segment files
  - Maintains in-memory index
  - Rotates segments when size limit reached
  - Produces snapshots
  - Performs crash recovery on startup

  Zed Engine does NOT answer read queries.
  """

  use GenServer

  alias Zed.{Header, Record, Index, Segment, Snapshot, Recovery}

  require Logger

  @default_max_segment_size 128 * 1024 * 1024  # 128MB
  @default_snapshot_interval 10_000  # Every 10k writes

  defstruct [
    :data_dir,
    :current_segment,
    :index,
    :snapshot_id,
    :write_count,
    :max_segment_size,
    :snapshot_interval
  ]

  @type t :: %__MODULE__{
          data_dir: String.t(),
          current_segment: Segment.t() | nil,
          index: Index.t(),
          snapshot_id: non_neg_integer(),
          write_count: non_neg_integer(),
          max_segment_size: non_neg_integer(),
          snapshot_interval: non_neg_integer()
        }

  # ============================================================================
  # Public API
  # ============================================================================

  @doc """
  Starts the Zed Engine GenServer.

  Options:
  - `:data_dir` - Required. Directory for segment and snapshot files.
  - `:max_segment_size` - Optional. Maximum segment size in bytes. Default: 128MB.
  - `:snapshot_interval` - Optional. Create snapshot every N writes. Default: 10000.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Writes a key-value pair (PUT operation).
  """
  @spec put(GenServer.server(), binary(), binary()) :: :ok | {:error, term()}
  def put(server \\ __MODULE__, key, value) do
    GenServer.call(server, {:write, :put, key, value})
  end

  @doc """
  Deletes a key (DELETE operation).
  """
  @spec delete(GenServer.server(), binary()) :: :ok | {:error, term()}
  def delete(server \\ __MODULE__, key) do
    GenServer.call(server, {:write, :delete, key, nil})
  end

  @doc """
  Creates a new snapshot and returns it.
  """
  @spec snapshot(GenServer.server()) :: {:ok, Snapshot.t()} | {:error, term()}
  def snapshot(server \\ __MODULE__) do
    GenServer.call(server, :snapshot)
  end

  @doc """
  Returns the current snapshot without creating a new one.
  Creates one if none exists.
  """
  @spec get_snapshot(GenServer.server()) :: {:ok, Snapshot.t()} | {:error, term()}
  def get_snapshot(server \\ __MODULE__) do
    GenServer.call(server, :get_snapshot)
  end

  @doc """
  Returns the current index (for debugging/testing).
  """
  @spec get_index(GenServer.server()) :: Index.t()
  def get_index(server \\ __MODULE__) do
    GenServer.call(server, :get_index)
  end

  @doc """
  Returns the data directory.
  """
  @spec get_data_dir(GenServer.server()) :: String.t()
  def get_data_dir(server \\ __MODULE__) do
    GenServer.call(server, :get_data_dir)
  end

  @doc """
  Gracefully stops the Zed Engine server.
  """
  @spec stop(GenServer.server()) :: :ok
  def stop(server \\ __MODULE__) do
    GenServer.stop(server, :normal)
  end

  # ============================================================================
  # GenServer Callbacks
  # ============================================================================

  @impl true
  def init(opts) do
    data_dir = Keyword.fetch!(opts, :data_dir)
    max_segment_size = Keyword.get(opts, :max_segment_size, @default_max_segment_size)
    snapshot_interval = Keyword.get(opts, :snapshot_interval, @default_snapshot_interval)

    Logger.info("Zed Engine starting with data_dir: #{data_dir}")

    # Ensure data directory exists
    :ok = ensure_data_dir(data_dir)

    # Perform crash recovery
    case Recovery.recover(data_dir) do
      {:ok, recovered_index, last_segment_id} ->
        Logger.info("Recovery complete. Index size: #{Index.size(recovered_index)}")

        # Open or create segment
        case open_or_create_segment(data_dir, last_segment_id, max_segment_size) do
          {:ok, segment} ->
            # Get latest snapshot ID
            snapshot_id = Snapshot.latest_id(data_dir) || 0

            state = %__MODULE__{
              data_dir: data_dir,
              current_segment: segment,
              index: recovered_index,
              snapshot_id: snapshot_id,
              write_count: 0,
              max_segment_size: max_segment_size,
              snapshot_interval: snapshot_interval
            }

            {:ok, state}

          {:error, reason} ->
            {:stop, {:segment_error, reason}}
        end

      {:error, reason} ->
        {:stop, {:recovery_error, reason}}
    end
  end

  @impl true
  def handle_call({:write, type, key, value}, _from, state) do
    case do_write(state, type, key, value) do
      {:ok, new_state} ->
        {:reply, :ok, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call(:snapshot, _from, state) do
    case do_snapshot(state) do
      {:ok, snapshot, new_state} ->
        {:reply, {:ok, snapshot}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call(:get_snapshot, _from, state) do
    snapshot = Snapshot.create(state.snapshot_id, state.index)
    {:reply, {:ok, snapshot}, state}
  end

  @impl true
  def handle_call(:get_index, _from, state) do
    {:reply, state.index, state}
  end

  @impl true
  def handle_call(:get_data_dir, _from, state) do
    {:reply, state.data_dir, state}
  end

  @impl true
  def terminate(reason, state) do
    Logger.info("Zed Engine terminating: #{inspect(reason)}")

    # Close current segment
    if state.current_segment do
      Segment.sync(state.current_segment)
      Segment.close(state.current_segment)
    end

    # Create final snapshot
    snapshot = Snapshot.create(state.snapshot_id + 1, state.index)
    Snapshot.write(state.data_dir, snapshot)

    :ok
  end

  # ============================================================================
  # Private Functions
  # ============================================================================

  defp ensure_data_dir(data_dir) do
    case File.mkdir_p(data_dir) do
      :ok -> :ok
      {:error, :eexist} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp open_or_create_segment(data_dir, 0, max_segment_size) do
    # No existing segments, create first one
    Segment.create(data_dir, 1, max_size: max_segment_size)
  end

  defp open_or_create_segment(data_dir, last_segment_id, max_segment_size) do
    # Try to open existing segment
    case Segment.open(data_dir, last_segment_id, max_size: max_segment_size) do
      {:ok, segment} ->
        {:ok, segment}

      {:error, _reason} ->
        # Create new segment
        Segment.create(data_dir, last_segment_id + 1, max_size: max_segment_size)
    end
  end

  defp do_write(state, type, key, value) do
    # Encode record
    record_binary = Record.encode(type, key, value)
    record_size = byte_size(record_binary)

    # Check if rotation needed
    state = maybe_rotate_segment(state, record_size)

    # Append to segment
    case Segment.append(state.current_segment, record_binary) do
      {:ok, new_segment, offset} ->
        # Sync to disk
        :ok = Segment.sync(new_segment)

        # Update index
        new_index = update_index(state.index, type, key, new_segment.id, offset, record_size)

        # Update state
        new_state = %{state |
          current_segment: new_segment,
          index: new_index,
          write_count: state.write_count + 1
        }

        # Maybe create snapshot
        new_state = maybe_auto_snapshot(new_state)

        {:ok, new_state}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp update_index(index, :delete, key, _segment_id, _offset, _size) do
    Index.delete(index, key)
  end

  defp update_index(index, _type, key, segment_id, offset, size) do
    Index.put(index, key, segment_id, offset, size)
  end

  defp maybe_rotate_segment(state, record_size) do
    if Segment.needs_rotation?(state.current_segment, record_size) do
      Logger.info("Rotating segment #{state.current_segment.id}")

      # Close current segment
      Segment.sync(state.current_segment)
      Segment.close(state.current_segment)

      # Create new segment
      new_segment_id = state.current_segment.id + 1
      {:ok, new_segment} = Segment.create(state.data_dir, new_segment_id, max_size: state.max_segment_size)

      %{state | current_segment: new_segment}
    else
      state
    end
  end

  defp maybe_auto_snapshot(state) do
    if rem(state.write_count, state.snapshot_interval) == 0 and state.write_count > 0 do
      Logger.info("Auto-creating snapshot at write count #{state.write_count}")
      case do_snapshot(state) do
        {:ok, _snapshot, new_state} -> new_state
        {:error, _reason} -> state
      end
    else
      state
    end
  end

  defp do_snapshot(state) do
    new_snapshot_id = state.snapshot_id + 1
    snapshot = Snapshot.create(new_snapshot_id, state.index)

    case Snapshot.write(state.data_dir, snapshot) do
      :ok ->
        Logger.info("Created snapshot #{new_snapshot_id}")
        {:ok, snapshot, %{state | snapshot_id: new_snapshot_id}}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
