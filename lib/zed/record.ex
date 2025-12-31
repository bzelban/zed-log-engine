defmodule Zed.Record do
  @moduledoc """
  ZED Record encoding/decoding.

  Record Header (13 bytes):
  - record_magic:   1 byte (0xDB)
  - record_version: 1 byte
  - flags:          1 byte (PUT=0x01, DELETE=0x02, UPDATE=0x04)
  - key_size:       2 bytes (uint16, big-endian)
  - value_size:     4 bytes (uint32, big-endian)
  - crc32:          4 bytes (checksum of key+value)

  Record Body:
  - key:   key_size bytes
  - value: value_size bytes
  """

  @record_magic 0xDB
  @record_version 1
  @header_size 13

  # Flags
  @flag_put 0x01
  @flag_delete 0x02
  @flag_update 0x04

  defstruct [:record_magic, :record_version, :flags, :key_size, :value_size, :crc32, :key, :value]

  @type record_type :: :put | :delete | :update
  @type t :: %__MODULE__{
          record_magic: non_neg_integer(),
          record_version: non_neg_integer(),
          flags: non_neg_integer(),
          key_size: non_neg_integer(),
          value_size: non_neg_integer(),
          crc32: non_neg_integer(),
          key: binary(),
          value: binary() | nil
        }

  @doc """
  Returns the record header size in bytes.
  """
  @spec header_size() :: non_neg_integer()
  def header_size, do: @header_size

  @doc """
  Calculates CRC32 checksum for key and value.
  """
  @spec calculate_crc(binary(), binary()) :: non_neg_integer()
  def calculate_crc(key, value) when is_binary(key) and is_binary(value) do
    :erlang.crc32(key <> value)
  end

  @doc """
  Converts record type atom to flag byte.
  """
  @spec type_to_flag(record_type()) :: non_neg_integer()
  def type_to_flag(:put), do: @flag_put
  def type_to_flag(:delete), do: @flag_delete
  def type_to_flag(:update), do: @flag_update

  @doc """
  Converts flag byte to record type atom.
  """
  @spec flag_to_type(non_neg_integer()) :: record_type()
  def flag_to_type(@flag_put), do: :put
  def flag_to_type(@flag_delete), do: :delete
  def flag_to_type(@flag_update), do: :update

  @doc """
  Encodes a record into binary format.
  For DELETE, value should be nil or empty binary.
  Returns the complete record binary (header + key + value).
  """
  @spec encode(record_type(), binary(), binary() | nil) :: binary()
  def encode(type, key, value) when is_binary(key) do
    value = value || <<>>
    key_size = byte_size(key)
    value_size = byte_size(value)
    flags = type_to_flag(type)
    crc = calculate_crc(key, value)

    <<
      @record_magic::unsigned-integer-size(8),
      @record_version::unsigned-integer-size(8),
      flags::unsigned-integer-size(8),
      key_size::unsigned-big-integer-size(16),
      value_size::unsigned-big-integer-size(32),
      crc::unsigned-big-integer-size(32),
      key::binary,
      value::binary
    >>
  end

  @doc """
  Calculates the total size of an encoded record.
  """
  @spec total_size(binary(), binary() | nil) :: non_neg_integer()
  def total_size(key, value) do
    value = value || <<>>
    @header_size + byte_size(key) + byte_size(value)
  end

  @doc """
  Decodes a record from binary.
  Returns {:ok, record, rest} where rest is the remaining binary after the record.
  """
  @spec decode(binary()) :: {:ok, t(), binary()} | {:error, atom()}
  def decode(<<
        @record_magic::unsigned-integer-size(8),
        record_version::unsigned-integer-size(8),
        flags::unsigned-integer-size(8),
        key_size::unsigned-big-integer-size(16),
        value_size::unsigned-big-integer-size(32),
        crc32::unsigned-big-integer-size(32),
        rest::binary
      >>) do
    total_body_size = key_size + value_size

    if byte_size(rest) >= total_body_size do
      <<key::binary-size(key_size), value::binary-size(value_size), remaining::binary>> = rest

      record = %__MODULE__{
        record_magic: @record_magic,
        record_version: record_version,
        flags: flags,
        key_size: key_size,
        value_size: value_size,
        crc32: crc32,
        key: key,
        value: if(value_size == 0, do: nil, else: value)
      }

      {:ok, record, remaining}
    else
      {:error, :incomplete_record}
    end
  end

  def decode(<<magic::unsigned-integer-size(8), _rest::binary>>) when magic != @record_magic do
    {:error, :invalid_record_magic}
  end

  def decode(binary) when byte_size(binary) < @header_size do
    {:error, :incomplete_header}
  end

  def decode(_), do: {:error, :invalid_record}

  @doc """
  Validates a record's CRC32 checksum.
  """
  @spec validate_crc(t()) :: :ok | {:error, :crc_mismatch}
  def validate_crc(%__MODULE__{key: key, value: value, crc32: stored_crc}) do
    value = value || <<>>
    calculated_crc = calculate_crc(key, value)

    if calculated_crc == stored_crc do
      :ok
    else
      {:error, :crc_mismatch}
    end
  end

  @doc """
  Decodes a record and validates its CRC.
  """
  @spec decode_and_validate(binary()) :: {:ok, t(), binary()} | {:error, atom()}
  def decode_and_validate(binary) do
    with {:ok, record, rest} <- decode(binary),
         :ok <- validate_crc(record) do
      {:ok, record, rest}
    end
  end

  @doc """
  Returns the record type from a decoded record.
  """
  @spec get_type(t()) :: record_type()
  def get_type(%__MODULE__{flags: flags}), do: flag_to_type(flags)
end
