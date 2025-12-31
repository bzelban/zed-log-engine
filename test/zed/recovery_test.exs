defmodule Zed.RecoveryTest do
  use ExUnit.Case

  alias Zed.{Recovery, Header, Record, Segment, Index}

  @moduletag :capture_log

  setup do
    test_id = :erlang.unique_integer([:positive])
    data_dir = Path.join(System.tmp_dir!(), "zed_recovery_test_#{test_id}")
    File.mkdir_p!(data_dir)

    on_exit(fn ->
      File.rm_rf!(data_dir)
    end)

    {:ok, data_dir: data_dir}
  end

  describe "recover/1" do
    test "returns empty index for empty directory", %{data_dir: data_dir} do
      assert {:ok, index, 0} = Recovery.recover(data_dir)
      assert Index.size(index) == 0
    end

    test "rebuilds index from segment", %{data_dir: data_dir} do
      # Create segment with records manually
      segment_path = Path.join(data_dir, "segment_00001.zed")

      header = Header.encode()
      record1 = Record.encode(:put, "key1", "value1")
      record2 = Record.encode(:put, "key2", "value2")

      File.write!(segment_path, header <> record1 <> record2)

      {:ok, index, 1} = Recovery.recover(data_dir)

      assert Index.size(index) == 2
      assert {:ok, _} = Index.lookup(index, "key1")
      assert {:ok, _} = Index.lookup(index, "key2")
    end

    test "handles DELETE records", %{data_dir: data_dir} do
      segment_path = Path.join(data_dir, "segment_00001.zed")

      header = Header.encode()
      record1 = Record.encode(:put, "key1", "value1")
      record2 = Record.encode(:delete, "key1", nil)

      File.write!(segment_path, header <> record1 <> record2)

      {:ok, index, 1} = Recovery.recover(data_dir)

      assert Index.size(index) == 0
      assert :not_found = Index.lookup(index, "key1")
    end

    test "scans multiple segments", %{data_dir: data_dir} do
      # Segment 1
      segment1_path = Path.join(data_dir, "segment_00001.zed")
      header1 = Header.encode()
      record1 = Record.encode(:put, "key1", "value1")
      File.write!(segment1_path, header1 <> record1)

      # Segment 2
      segment2_path = Path.join(data_dir, "segment_00002.zed")
      header2 = Header.encode()
      record2 = Record.encode(:put, "key2", "value2")
      File.write!(segment2_path, header2 <> record2)

      {:ok, index, 2} = Recovery.recover(data_dir)

      assert Index.size(index) == 2
      assert {:ok, _} = Index.lookup(index, "key1")
      assert {:ok, _} = Index.lookup(index, "key2")
    end
  end

  describe "corrupted records" do
    test "truncates incomplete record", %{data_dir: data_dir} do
      segment_path = Path.join(data_dir, "segment_00001.zed")

      header = Header.encode()
      record1 = Record.encode(:put, "key1", "value1")
      # Incomplete record - just part of header
      incomplete = <<0xDB, 1, 1, 0, 5>>

      File.write!(segment_path, header <> record1 <> incomplete)

      original_size = File.stat!(segment_path).size

      {:ok, index, 1} = Recovery.recover(data_dir)

      # Should have truncated the incomplete record
      new_size = File.stat!(segment_path).size
      assert new_size < original_size

      # Valid record should still be there
      assert {:ok, _} = Index.lookup(index, "key1")
    end

    test "truncates record with invalid CRC", %{data_dir: data_dir} do
      segment_path = Path.join(data_dir, "segment_00001.zed")

      header = Header.encode()
      record1 = Record.encode(:put, "key1", "value1")

      # Create a record with bad CRC
      key = "key2"
      value = "value2"
      key_size = byte_size(key)
      value_size = byte_size(value)
      bad_crc = 12345  # Definitely wrong

      bad_record = <<
        0xDB::8, 1::8, 0x01::8,
        key_size::unsigned-big-16,
        value_size::unsigned-big-32,
        bad_crc::unsigned-big-32,
        key::binary,
        value::binary
      >>

      File.write!(segment_path, header <> record1 <> bad_record)

      {:ok, index, 1} = Recovery.recover(data_dir)

      # Only valid record should be indexed
      assert Index.size(index) == 1
      assert {:ok, _} = Index.lookup(index, "key1")
      assert :not_found = Index.lookup(index, "key2")
    end
  end

  describe "validate_header/1" do
    test "accepts valid header", %{data_dir: data_dir} do
      segment_path = Path.join(data_dir, "segment_00001.zed")
      File.write!(segment_path, Header.encode())

      {:ok, file} = :file.open(segment_path, [:read, :binary, :raw])
      assert :ok = Recovery.validate_header(file)
      :file.close(file)
    end

    test "rejects invalid magic", %{data_dir: data_dir} do
      segment_path = Path.join(data_dir, "segment_00001.zed")
      invalid_header = <<"XXXX", 1::16, 32::16, 0::64, 0::32, 0::96>>
      File.write!(segment_path, invalid_header)

      {:ok, file} = :file.open(segment_path, [:read, :binary, :raw])
      assert {:error, :invalid_magic} = Recovery.validate_header(file)
      :file.close(file)
    end
  end
end
