defmodule Zed.RecordTest do
  use ExUnit.Case, async: true

  alias Zed.Record

  describe "encode/3" do
    test "encodes PUT record" do
      binary = Record.encode(:put, "key", "value")
      assert is_binary(binary)
      # 13 byte header + 3 byte key + 5 byte value = 21 bytes
      assert byte_size(binary) == 21
    end

    test "encodes DELETE record with nil value" do
      binary = Record.encode(:delete, "key", nil)
      assert is_binary(binary)
      # 13 byte header + 3 byte key + 0 byte value = 16 bytes
      assert byte_size(binary) == 16
    end

    test "starts with record magic 0xDB" do
      binary = Record.encode(:put, "k", "v")
      <<magic::8, _rest::binary>> = binary
      assert magic == 0xDB
    end

    test "includes correct flags for PUT" do
      binary = Record.encode(:put, "k", "v")
      <<_magic::8, _version::8, flags::8, _rest::binary>> = binary
      assert flags == 0x01
    end

    test "includes correct flags for DELETE" do
      binary = Record.encode(:delete, "k", nil)
      <<_magic::8, _version::8, flags::8, _rest::binary>> = binary
      assert flags == 0x02
    end

    test "includes key and value sizes" do
      binary = Record.encode(:put, "abc", "defgh")
      <<_magic::8, _version::8, _flags::8,
        key_size::unsigned-big-16, value_size::unsigned-big-32,
        _rest::binary>> = binary
      assert key_size == 3
      assert value_size == 5
    end
  end

  describe "decode/1" do
    test "decodes PUT record" do
      binary = Record.encode(:put, "hello", "world")
      assert {:ok, record, rest} = Record.decode(binary)
      assert record.key == "hello"
      assert record.value == "world"
      assert rest == <<>>
    end

    test "decodes DELETE record" do
      binary = Record.encode(:delete, "hello", nil)
      assert {:ok, record, rest} = Record.decode(binary)
      assert record.key == "hello"
      assert record.value == nil
      assert rest == <<>>
    end

    test "returns remaining bytes" do
      binary = Record.encode(:put, "k", "v") <> "extra"
      assert {:ok, _record, rest} = Record.decode(binary)
      assert rest == "extra"
    end

    test "returns error for invalid magic" do
      binary = <<0xFF, 1, 1, 0::16, 0::32, 0::32>>
      assert {:error, :invalid_record_magic} = Record.decode(binary)
    end

    test "returns error for incomplete header" do
      assert {:error, :incomplete_header} = Record.decode(<<0xDB, 1, 1>>)
    end

    test "returns error for incomplete body" do
      # Header says key is 10 bytes but we only provide 3
      header = <<0xDB, 1, 1, 0::8, 10::8, 0::32, 0::32>>
      assert {:error, :incomplete_record} = Record.decode(header <> "abc")
    end
  end

  describe "validate_crc/1" do
    test "accepts valid CRC" do
      binary = Record.encode(:put, "key", "value")
      {:ok, record, _} = Record.decode(binary)
      assert :ok = Record.validate_crc(record)
    end

    test "rejects invalid CRC" do
      binary = Record.encode(:put, "key", "value")
      {:ok, record, _} = Record.decode(binary)
      record = %{record | crc32: 12345}
      assert {:error, :crc_mismatch} = Record.validate_crc(record)
    end
  end

  describe "decode_and_validate/1" do
    test "decodes and validates in one step" do
      binary = Record.encode(:put, "key", "value")
      assert {:ok, record, _} = Record.decode_and_validate(binary)
      assert record.key == "key"
      assert record.value == "value"
    end

    test "returns error for invalid CRC" do
      binary = Record.encode(:put, "key", "value")
      # Corrupt the CRC
      corrupted = binary_part(binary, 0, byte_size(binary) - 5) <> <<0, 0, 0, 0, 0>>
      assert {:error, _} = Record.decode_and_validate(corrupted)
    end
  end

  describe "calculate_crc/2" do
    test "produces consistent results" do
      crc1 = Record.calculate_crc("key", "value")
      crc2 = Record.calculate_crc("key", "value")
      assert crc1 == crc2
    end

    test "produces different results for different data" do
      crc1 = Record.calculate_crc("key1", "value1")
      crc2 = Record.calculate_crc("key2", "value2")
      assert crc1 != crc2
    end
  end

  describe "total_size/2" do
    test "calculates correct size" do
      assert Record.total_size("abc", "defgh") == 13 + 3 + 5
    end

    test "handles nil value" do
      assert Record.total_size("abc", nil) == 13 + 3 + 0
    end
  end

  describe "get_type/1" do
    test "returns :put for PUT flag" do
      binary = Record.encode(:put, "k", "v")
      {:ok, record, _} = Record.decode(binary)
      assert Record.get_type(record) == :put
    end

    test "returns :delete for DELETE flag" do
      binary = Record.encode(:delete, "k", nil)
      {:ok, record, _} = Record.decode(binary)
      assert Record.get_type(record) == :delete
    end
  end

  test "header_size/0 returns 13" do
    assert Record.header_size() == 13
  end
end
