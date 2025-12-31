defmodule Zed.Segment do
  @moduledoc """
  Segment file management for ZED Storage Engine.

  Segment files:
  - Named: segment_XXXXX.zed
  - Start with 32-byte header
  - Append-only
  - Rotate when size limit exceeded
  """

  alias Zed.Header

  @default_max_size 128 * 1024 * 1024  # 128MB

  defstruct [
    :id,
    :path,
    :file,
    :current_offset,
    :max_size
  ]

  @type t :: %__MODULE__{
          id: non_neg_integer(),
          path: String.t(),
          file: :file.io_device() | nil,
          current_offset: non_neg_integer(),
          max_size: non_neg_integer()
        }

  @doc """
  Generates a segment filename.
  """
  @spec filename(non_neg_integer()) :: String.t()
  def filename(segment_id) do
    id_str = segment_id |> Integer.to_string() |> String.pad_leading(5, "0")
    "segment_#{id_str}.zed"
  end

  @doc """
  Generates the full path for a segment file.
  """
  @spec path(String.t(), non_neg_integer()) :: String.t()
  def path(data_dir, segment_id) do
    Path.join(data_dir, filename(segment_id))
  end

  @doc """
  Creates a new segment with a fresh header.
  """
  @spec create(String.t(), non_neg_integer(), keyword()) :: {:ok, t()} | {:error, term()}
  def create(data_dir, segment_id, opts \\ []) do
    max_size = Keyword.get(opts, :max_size, @default_max_size)
    segment_path = path(data_dir, segment_id)

    case :file.open(segment_path, [:write, :binary, :raw]) do
      {:ok, file} ->
        header = Header.encode()

        case :file.write(file, header) do
          :ok ->
            segment = %__MODULE__{
              id: segment_id,
              path: segment_path,
              file: file,
              current_offset: Header.size(),
              max_size: max_size
            }
            {:ok, segment}

          {:error, reason} ->
            :file.close(file)
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Opens an existing segment for appending.
  Validates the header and positions at EOF.
  """
  @spec open(String.t(), non_neg_integer(), keyword()) :: {:ok, t()} | {:error, term()}
  def open(data_dir, segment_id, opts \\ []) do
    max_size = Keyword.get(opts, :max_size, @default_max_size)
    segment_path = path(data_dir, segment_id)

    case :file.open(segment_path, [:read, :write, :binary, :raw]) do
      {:ok, file} ->
        with {:ok, header_binary} <- :file.read(file, Header.size()),
             {:ok, _header} <- Header.decode_and_validate(header_binary),
             {:ok, eof_pos} <- :file.position(file, :eof) do
          segment = %__MODULE__{
            id: segment_id,
            path: segment_path,
            file: file,
            current_offset: eof_pos,
            max_size: max_size
          }
          {:ok, segment}
        else
          {:error, reason} ->
            :file.close(file)
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Appends data to the segment.
  Returns the offset where data was written.
  """
  @spec append(t(), binary()) :: {:ok, t(), non_neg_integer()} | {:error, term()}
  def append(%__MODULE__{file: file, current_offset: offset} = segment, data) do
    case :file.write(file, data) do
      :ok ->
        new_offset = offset + byte_size(data)
        {:ok, %{segment | current_offset: new_offset}, offset}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Syncs the segment file to disk.
  """
  @spec sync(t()) :: :ok | {:error, term()}
  def sync(%__MODULE__{file: file}) do
    :file.sync(file)
  end

  @doc """
  Closes the segment file.
  """
  @spec close(t()) :: :ok | {:error, term()}
  def close(%__MODULE__{file: nil}), do: :ok
  def close(%__MODULE__{file: file}) do
    :file.close(file)
  end

  @doc """
  Checks if the segment needs rotation based on size.
  """
  @spec needs_rotation?(t(), non_neg_integer()) :: boolean()
  def needs_rotation?(%__MODULE__{current_offset: offset, max_size: max_size}, record_size) do
    offset + record_size > max_size
  end

  @doc """
  Returns the current size of the segment.
  """
  @spec current_size(t()) :: non_neg_integer()
  def current_size(%__MODULE__{current_offset: offset}), do: offset

  @doc """
  Truncates the segment at the given offset.
  Used for crash recovery.
  """
  @spec truncate(t(), non_neg_integer()) :: {:ok, t()} | {:error, term()}
  def truncate(%__MODULE__{file: file} = segment, offset) do
    with {:ok, _} <- :file.position(file, offset),
         :ok <- :file.truncate(file) do
      {:ok, %{segment | current_offset: offset}}
    end
  end

  @doc """
  Lists all segment files in a directory, sorted by ID.
  """
  @spec list_segments(String.t()) :: [non_neg_integer()]
  def list_segments(data_dir) do
    case File.ls(data_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.match?(&1, ~r/^segment_\d+\.zed$/))
        |> Enum.map(fn name ->
          name
          |> String.replace(~r/^segment_/, "")
          |> String.replace(~r/\.zed$/, "")
          |> String.to_integer()
        end)
        |> Enum.sort()

      {:error, _} ->
        []
    end
  end

  @doc """
  Returns the next segment ID based on existing segments.
  """
  @spec next_id(String.t()) :: non_neg_integer()
  def next_id(data_dir) do
    case list_segments(data_dir) do
      [] -> 1
      ids -> Enum.max(ids) + 1
    end
  end
end
