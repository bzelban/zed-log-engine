defmodule Zed.Snapshot do
  @moduledoc """
  Snapshot management for ZED Storage Engine.

  Snapshot:
  - Contains only index data (not segment content)
  - Immutable once created
  - Version number increments on each snapshot
  - Used by readers (Req B) for lookups

  Snapshot file format:
  - snapshot_XXXXX.zed.idx
  - Uses :erlang.term_to_binary for serialization
  """

  alias Zed.Index

  @snapshot_version 1

  defstruct [:version, :snapshot_id, :entries, :created_at]

  @type t :: %__MODULE__{
          version: non_neg_integer(),
          snapshot_id: non_neg_integer(),
          entries: Index.t(),
          created_at: non_neg_integer()
        }

  @doc """
  Generates a snapshot filename.
  """
  @spec filename(non_neg_integer()) :: String.t()
  def filename(snapshot_id) do
    id_str = snapshot_id |> Integer.to_string() |> String.pad_leading(5, "0")
    "snapshot_#{id_str}.zed.idx"
  end

  @doc """
  Generates the full path for a snapshot file.
  """
  @spec path(String.t(), non_neg_integer()) :: String.t()
  def path(data_dir, snapshot_id) do
    Path.join(data_dir, filename(snapshot_id))
  end

  @doc """
  Creates a new snapshot from the current index.
  """
  @spec create(non_neg_integer(), Index.t()) :: t()
  def create(snapshot_id, index) do
    %__MODULE__{
      version: @snapshot_version,
      snapshot_id: snapshot_id,
      entries: index,
      created_at: System.system_time(:millisecond)
    }
  end

  @doc """
  Encodes a snapshot to binary format.
  """
  @spec encode(t()) :: binary()
  def encode(%__MODULE__{} = snapshot) do
    :erlang.term_to_binary(snapshot)
  end

  @doc """
  Decodes a snapshot from binary format.
  """
  @spec decode(binary()) :: {:ok, t()} | {:error, term()}
  def decode(binary) do
    try do
      case :erlang.binary_to_term(binary) do
        %__MODULE__{} = snapshot -> {:ok, snapshot}
        _ -> {:error, :invalid_snapshot_format}
      end
    rescue
      _ -> {:error, :decode_error}
    end
  end

  @doc """
  Writes a snapshot to disk atomically.
  Uses a temporary file and rename for atomicity.
  """
  @spec write(String.t(), t()) :: :ok | {:error, term()}
  def write(data_dir, %__MODULE__{snapshot_id: id} = snapshot) do
    final_path = path(data_dir, id)
    temp_path = final_path <> ".tmp"

    binary = encode(snapshot)

    with :ok <- File.write(temp_path, binary),
         :ok <- File.rename(temp_path, final_path) do
      :ok
    else
      {:error, reason} ->
        File.rm(temp_path)
        {:error, reason}
    end
  end

  @doc """
  Loads a snapshot from disk.
  """
  @spec load(String.t(), non_neg_integer()) :: {:ok, t()} | {:error, term()}
  def load(data_dir, snapshot_id) do
    snapshot_path = path(data_dir, snapshot_id)

    with {:ok, binary} <- File.read(snapshot_path),
         {:ok, snapshot} <- decode(binary) do
      {:ok, snapshot}
    end
  end

  @doc """
  Lists all snapshot files in a directory, sorted by ID.
  """
  @spec list_snapshots(String.t()) :: [non_neg_integer()]
  def list_snapshots(data_dir) do
    case File.ls(data_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.match?(&1, ~r/^snapshot_\d+\.zed\.idx$/))
        |> Enum.map(fn name ->
          name
          |> String.replace(~r/^snapshot_/, "")
          |> String.replace(~r/\.zed\.idx$/, "")
          |> String.to_integer()
        end)
        |> Enum.sort()

      {:error, _} ->
        []
    end
  end

  @doc """
  Returns the latest snapshot ID, or nil if no snapshots exist.
  """
  @spec latest_id(String.t()) :: non_neg_integer() | nil
  def latest_id(data_dir) do
    case list_snapshots(data_dir) do
      [] -> nil
      ids -> Enum.max(ids)
    end
  end

  @doc """
  Loads the latest snapshot from disk.
  """
  @spec load_latest(String.t()) :: {:ok, t()} | {:error, :no_snapshots} | {:error, term()}
  def load_latest(data_dir) do
    case latest_id(data_dir) do
      nil -> {:error, :no_snapshots}
      id -> load(data_dir, id)
    end
  end

  @doc """
  Looks up a key in the snapshot's index.
  """
  @spec lookup(t(), binary()) :: {:ok, Index.entry()} | :not_found
  def lookup(%__MODULE__{entries: entries}, key) do
    Index.lookup(entries, key)
  end
end
