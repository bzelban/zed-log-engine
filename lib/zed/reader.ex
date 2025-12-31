defmodule Zed.Reader do
  @moduledoc """
  Read path for ZED Storage Engine (Req B).

  Reader:
  - Uses snapshot for key lookups
  - Reads value from disk using snapshot reference
  - Does not block writes
  - Multiple readers can work in parallel
  """

  alias Zed.{Snapshot, Segment, Record, Header}

  @doc """
  Gets a value by key using the given snapshot.
  """
  @spec get(Snapshot.t() | String.t(), binary(), keyword()) :: {:ok, binary()} | :not_found | {:error, term()}
  def get(%Snapshot{} = snapshot, key, opts \\ []) do
    data_dir = Keyword.fetch!(opts, :data_dir)

    case Snapshot.lookup(snapshot, key) do
      {:ok, {segment_id, offset, size}} ->
        read_value(data_dir, segment_id, offset, size)

      :not_found ->
        :not_found
    end
  end

  @doc """
  Reads a value from a specific segment location.
  """
  @spec read_value(String.t(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, binary()} | {:error, term()}
  def read_value(data_dir, segment_id, offset, size) do
    segment_path = Segment.path(data_dir, segment_id)

    case :file.open(segment_path, [:read, :binary, :raw]) do
      {:ok, file} ->
        result = do_read_value(file, offset, size)
        :file.close(file)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp do_read_value(file, offset, size) do
    case :file.position(file, offset) do
      {:ok, ^offset} ->
        case :file.read(file, size) do
          {:ok, data} when byte_size(data) == size ->
            case Record.decode_and_validate(data) do
              {:ok, record, _rest} ->
                case Record.get_type(record) do
                  :delete -> :not_found
                  _ -> {:ok, record.value}
                end

              {:error, reason} ->
                {:error, reason}
            end

          {:ok, _} ->
            {:error, :incomplete_read}

          :eof ->
            {:error, :eof}

          {:error, reason} ->
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Lists all keys in a snapshot.
  """
  @spec keys(Snapshot.t()) :: [binary()]
  def keys(%Snapshot{entries: entries}) do
    Map.keys(entries)
  end

  @doc """
  Returns the number of entries in a snapshot.
  """
  @spec count(Snapshot.t()) :: non_neg_integer()
  def count(%Snapshot{entries: entries}) do
    map_size(entries)
  end
end
