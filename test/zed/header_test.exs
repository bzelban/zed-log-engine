defmodule Zed.HeaderTest do
  use ExUnit.Case, async: true

  alias Zed.Header

  describe "encode/1" do
    test "produces a 32-byte binary" do
      header = Header.encode(1_700_000_000_000)
      assert byte_size(header) == 32
    end

    test "starts with magic bytes ZED1" do
      header = Header.encode(1_700_000_000_000)
      <<"ZED1", _rest::binary>> = header
    end

    test "includes format version" do
      header = Header.encode(1_700_000_000_000)
      <<"ZED1", version::unsigned-big-integer-size(16), _rest::binary>> = header
      assert version == 1
    end

    test "includes header size" do
      header = Header.encode(1_700_000_000_000)
      <<"ZED1", _version::16, size::unsigned-big-integer-size(16), _rest::binary>> = header
      assert size == 32
    end

    test "includes timestamp" do
      ts = 1_700_000_000_000
      header = Header.encode(ts)
      <<"ZED1", _::32, created::unsigned-big-integer-size(64), _rest::binary>> = header
      assert created == ts
    end
  end

  describe "decode/1" do
    test "decodes a valid header" do
      original = Header.encode(1_700_000_000_000)
      assert {:ok, header} = Header.decode(original)
      assert header.magic == "ZED1"
      assert header.format_version == 1
      assert header.header_size == 32
      assert header.created_at == 1_700_000_000_000
    end

    test "returns error for invalid binary" do
      assert {:error, :invalid_header} = Header.decode(<<1, 2, 3>>)
    end

    test "returns error for wrong size" do
      assert {:error, :invalid_header} = Header.decode(<<0::128>>)
    end
  end

  describe "validate/1" do
    test "accepts valid header" do
      {:ok, header} = Header.decode(Header.encode())
      assert :ok = Header.validate(header)
    end

    test "rejects invalid magic" do
      {:ok, header} = Header.decode(Header.encode())
      header = %{header | magic: "XXXX"}
      assert {:error, :invalid_magic} = Header.validate(header)
    end

    test "rejects unsupported version" do
      {:ok, header} = Header.decode(Header.encode())
      header = %{header | format_version: 999}
      assert {:error, :unsupported_version} = Header.validate(header)
    end

    test "rejects invalid header size" do
      {:ok, header} = Header.decode(Header.encode())
      header = %{header | header_size: 16}
      assert {:error, :invalid_header_size} = Header.validate(header)
    end
  end

  describe "decode_and_validate/1" do
    test "decodes and validates in one step" do
      header_binary = Header.encode()
      assert {:ok, header} = Header.decode_and_validate(header_binary)
      assert header.magic == "ZED1"
    end

    test "returns error for invalid header" do
      assert {:error, _} = Header.decode_and_validate(<<"XXXX", 0::224>>)
    end
  end

  test "size/0 returns 32" do
    assert Header.size() == 32
  end

  test "format_version/0 returns 1" do
    assert Header.format_version() == 1
  end
end
