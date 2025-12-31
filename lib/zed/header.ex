defmodule Zed.Header do
  @moduledoc """
  ZED File Header encoding/decoding.

  Header Layout (32 bytes):
  - magic:          4 bytes ("ZED1")
  - format_version: 2 bytes (uint16, big-endian)
  - header_size:    2 bytes (uint16, big-endian)
  - created_at:     8 bytes (Unix timestamp in ms, big-endian)
  - flags:          4 bytes (reserved)
  - reserved:       12 bytes (future use)
  """

  @magic "ZED1"
  @format_version 1
  @header_size 32
  @supported_versions [1]

  defstruct [:magic, :format_version, :header_size, :created_at, :flags, :reserved]

  @type t :: %__MODULE__{
          magic: binary(),
          format_version: non_neg_integer(),
          header_size: non_neg_integer(),
          created_at: non_neg_integer(),
          flags: non_neg_integer(),
          reserved: binary()
        }

  @doc """
  Returns the header size in bytes.
  """
  @spec size() :: non_neg_integer()
  def size, do: @header_size

  @doc """
  Returns the current format version.
  """
  @spec format_version() :: non_neg_integer()
  def format_version, do: @format_version

  @doc """
  Encodes a new header with the given timestamp.
  Returns a 32-byte binary.
  """
  @spec encode(non_neg_integer()) :: binary()
  def encode(created_at) when is_integer(created_at) do
    magic = @magic
    format_version = @format_version
    header_size = @header_size

    <<
      magic::binary,
      format_version::unsigned-big-integer-size(16),
      header_size::unsigned-big-integer-size(16),
      created_at::unsigned-big-integer-size(64),
      0::unsigned-big-integer-size(32),
      0::unsigned-big-integer-size(96)
    >>
  end

  @doc """
  Encodes a header with the current timestamp.
  """
  @spec encode() :: binary()
  def encode do
    encode(System.system_time(:millisecond))
  end

  @doc """
  Decodes a binary into a header struct.
  """
  @spec decode(binary()) :: {:ok, t()} | {:error, atom()}
  def decode(<<
        magic::binary-size(4),
        format_version::unsigned-big-integer-size(16),
        header_size::unsigned-big-integer-size(16),
        created_at::unsigned-big-integer-size(64),
        flags::unsigned-big-integer-size(32),
        reserved::binary-size(12)
      >>) do
    {:ok,
     %__MODULE__{
       magic: magic,
       format_version: format_version,
       header_size: header_size,
       created_at: created_at,
       flags: flags,
       reserved: reserved
     }}
  end

  def decode(_), do: {:error, :invalid_header}

  @doc """
  Validates a decoded header.
  Checks magic bytes and version compatibility.
  """
  @spec validate(t()) :: :ok | {:error, atom()}
  def validate(%__MODULE__{magic: magic}) when magic != @magic do
    {:error, :invalid_magic}
  end

  def validate(%__MODULE__{format_version: version}) when version not in @supported_versions do
    {:error, :unsupported_version}
  end

  def validate(%__MODULE__{header_size: size}) when size < @header_size do
    {:error, :invalid_header_size}
  end

  def validate(%__MODULE__{}), do: :ok

  @doc """
  Decodes and validates a header in one step.
  """
  @spec decode_and_validate(binary()) :: {:ok, t()} | {:error, atom()}
  def decode_and_validate(binary) do
    with {:ok, header} <- decode(binary),
         :ok <- validate(header) do
      {:ok, header}
    end
  end
end
