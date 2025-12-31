defmodule Zed.Recovery do
  @moduledoc """
  Crash recovery for ZED Storage Engine.

  Recovery algorithm:
  1. Load latest snapshot (if exists)
  2. Scan segments from snapshot point forward
  3. Validate each record's CRC
  4. Truncate corrupted records
  5. Rebuild index from valid records
  """

  alias Zed.{Header, Record, Index, Segment, Snapshot}

  require Logger

  @doc """
  Performs full recovery from disk.
  Returns the rebuilt index and the last valid segment.
  """
  @spec recover(String.t()) :: {:ok, Index.t(), non_neg_integer()} | {:error, term()}
  def recover(data_dir) do
    # Try to load latest snapshot
    {base_index, start_from_segment} = load_base_state(data_dir)

    # Get all segment IDs
    segment_ids = Segment.list_segments(data_dir)

    if segment_ids == [] do
      {:ok, base_index, 0}
    else
      # Scan segments and rebuild index
      case scan_segments(data_dir, segment_ids, base_index) do
        {:ok, final_index, last_segment_id} ->
          {:ok, final_index, last_segment_id}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Loads base state from latest snapshot or returns empty index.
  """
  @spec load_base_state(String.t()) :: {Index.t(), non_neg_integer()}
  def load_base_state(data_dir) do
    case Snapshot.load_latest(data_dir) do
      {:ok, snapshot} ->
        Logger.info("Loaded snapshot #{snapshot.snapshot_id}")
        {snapshot.entries, 0}

      {:error, :no_snapshots} ->
        Logger.info("No snapshots found, starting fresh")
        {Index.new(), 0}

      {:error, reason} ->
        Logger.warning("Failed to load snapshot: #{inspect(reason)}, starting fresh")
        {Index.new(), 0}
    end
  end

  @doc """
  Scans segments and rebuilds index.
  Truncates any corrupted records found.
  """
  @spec scan_segments(String.t(), [non_neg_integer()], Index.t()) ::
          {:ok, Index.t(), non_neg_integer()} | {:error, term()}
  def scan_segments(data_dir, segment_ids, initial_index) do
    Enum.reduce_while(segment_ids, {:ok, initial_index, 0}, fn segment_id, {:ok, index, _} ->
      case scan_segment(data_dir, segment_id, index) do
        {:ok, new_index} ->
          {:cont, {:ok, new_index, segment_id}}

        {:error, :truncated, new_index} ->
          Logger.warning("Segment #{segment_id} was truncated during recovery")
          {:halt, {:ok, new_index, segment_id}}

        {:error, reason} ->
          Logger.error("Failed to scan segment #{segment_id}: #{inspect(reason)}")
          {:halt, {:error, reason}}
      end
    end)
  end

  @doc """
  Scans a single segment file and updates the index.
  """
  @spec scan_segment(String.t(), non_neg_integer(), Index.t()) ::
          {:ok, Index.t()} | {:error, :truncated, Index.t()} | {:error, term()}
  def scan_segment(data_dir, segment_id, index) do
    segment_path = Segment.path(data_dir, segment_id)

    case :file.open(segment_path, [:read, :write, :binary, :raw]) do
      {:ok, file} ->
        result = scan_segment_file(file, segment_id, Header.size(), index)
        :file.close(file)
        result

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Scans a segment file starting from the given offset.
  """
  @spec scan_segment_file(:file.io_device(), non_neg_integer(), non_neg_integer(), Index.t()) ::
          {:ok, Index.t()} | {:error, :truncated, Index.t()} | {:error, term()}
  def scan_segment_file(file, segment_id, offset, index) do
    # First validate header
    case :file.position(file, 0) do
      {:ok, 0} ->
        case validate_header(file) do
          :ok ->
            scan_records(file, segment_id, offset, index)

          {:error, reason} ->
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Validates the segment header.
  """
  @spec validate_header(:file.io_device()) :: :ok | {:error, term()}
  def validate_header(file) do
    case :file.read(file, Header.size()) do
      {:ok, header_binary} ->
        case Header.decode_and_validate(header_binary) do
          {:ok, _header} -> :ok
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}

      :eof ->
        {:error, :empty_segment}
    end
  end

  @doc """
  Scans records starting from the given offset.
  """
  @spec scan_records(:file.io_device(), non_neg_integer(), non_neg_integer(), Index.t()) ::
          {:ok, Index.t()} | {:error, :truncated, Index.t()} | {:error, term()}
  def scan_records(file, segment_id, offset, index) do
    case :file.position(file, offset) do
      {:ok, ^offset} ->
        do_scan_records(file, segment_id, offset, index)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp do_scan_records(file, segment_id, offset, index) do
    # Try to read a record header
    record_header_size = Record.header_size()

    case :file.read(file, record_header_size) do
      {:ok, header_binary} when byte_size(header_binary) == 13 ->
        # Parse header to get body size
        case parse_record_header(header_binary) do
          {:ok, key_size, value_size} ->
            body_size = key_size + value_size

            case :file.read(file, body_size) do
              {:ok, body_binary} when byte_size(body_binary) == body_size ->
                full_record = header_binary <> body_binary
                record_size = record_header_size + body_size

                case Record.decode_and_validate(full_record) do
                  {:ok, record, _rest} ->
                    new_index = update_index(index, record, segment_id, offset, record_size)
                    do_scan_records(file, segment_id, offset + record_size, new_index)

                  {:error, :crc_mismatch} ->
                    Logger.warning("CRC mismatch at offset #{offset}, truncating")
                    truncate_at(file, offset)
                    {:error, :truncated, index}

                  {:error, reason} ->
                    Logger.warning("Invalid record at offset #{offset}: #{inspect(reason)}")
                    truncate_at(file, offset)
                    {:error, :truncated, index}
                end

              {:ok, _partial} ->
                Logger.warning("Incomplete record body at offset #{offset}, truncating")
                truncate_at(file, offset)
                {:error, :truncated, index}

              :eof ->
                Logger.warning("EOF during record body read at offset #{offset}, truncating")
                truncate_at(file, offset)
                {:error, :truncated, index}

              {:error, reason} ->
                {:error, reason}
            end

          {:error, reason} ->
            Logger.warning("Invalid record header at offset #{offset}: #{inspect(reason)}")
            truncate_at(file, offset)
            {:error, :truncated, index}
        end

      {:ok, _partial} ->
        Logger.warning("Incomplete record header at offset #{offset}, truncating")
        truncate_at(file, offset)
        {:error, :truncated, index}

      :eof ->
        # End of file, normal termination
        {:ok, index}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp parse_record_header(<<
         0xDB::unsigned-integer-size(8),
         _record_version::unsigned-integer-size(8),
         _flags::unsigned-integer-size(8),
         key_size::unsigned-big-integer-size(16),
         value_size::unsigned-big-integer-size(32),
         _crc32::unsigned-big-integer-size(32)
       >>) do
    {:ok, key_size, value_size}
  end

  defp parse_record_header(_), do: {:error, :invalid_record_header}

  defp truncate_at(file, offset) do
    :file.position(file, offset)
    :file.truncate(file)
  end

  defp update_index(index, record, segment_id, offset, size) do
    case Record.get_type(record) do
      :delete ->
        Index.delete(index, record.key)

      _put_or_update ->
        Index.put(index, record.key, segment_id, offset, size)
    end
  end
end
