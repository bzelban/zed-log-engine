defmodule Zed.EngineTest do
  use ExUnit.Case

  alias Zed.{Engine, Reader, Snapshot}

  @moduletag :capture_log

  setup do
    # Create a unique temp directory for each test
    test_id = :erlang.unique_integer([:positive])
    data_dir = Path.join(System.tmp_dir!(), "zed_test_#{test_id}")
    File.mkdir_p!(data_dir)

    on_exit(fn ->
      File.rm_rf!(data_dir)
    end)

    {:ok, data_dir: data_dir}
  end

  describe "start_link/1" do
    test "starts with valid options", %{data_dir: data_dir} do
      assert {:ok, pid} = Engine.start_link(data_dir: data_dir, name: :"test_#{:rand.uniform(100000)}")
      assert Process.alive?(pid)
      GenServer.stop(pid)
    end

    test "creates data directory if not exists", %{data_dir: data_dir} do
      new_dir = Path.join(data_dir, "subdir")
      refute File.exists?(new_dir)

      {:ok, pid} = Engine.start_link(data_dir: new_dir, name: :"test_#{:rand.uniform(100000)}")
      assert File.exists?(new_dir)
      GenServer.stop(pid)
    end

    test "creates first segment file", %{data_dir: data_dir} do
      {:ok, pid} = Engine.start_link(data_dir: data_dir, name: :"test_#{:rand.uniform(100000)}")

      files = File.ls!(data_dir)
      assert "segment_00001.zed" in files

      GenServer.stop(pid)
    end
  end

  describe "put/3" do
    test "writes key-value pair", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      assert :ok = Engine.put(name, "key1", "value1")

      index = Engine.get_index(name)
      assert Map.has_key?(index, "key1")

      Engine.stop(name)
    end

    test "updates existing key", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      :ok = Engine.put(name, "key1", "value1")
      :ok = Engine.put(name, "key1", "value2")

      {:ok, snapshot} = Engine.get_snapshot(name)
      {:ok, value} = Reader.get(snapshot, "key1", data_dir: data_dir)
      assert value == "value2"

      Engine.stop(name)
    end

    test "maintains FIFO order", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      :ok = Engine.put(name, "key1", "first")
      :ok = Engine.put(name, "key2", "second")
      :ok = Engine.put(name, "key3", "third")

      {:ok, snapshot} = Engine.get_snapshot(name)
      assert {:ok, "first"} = Reader.get(snapshot, "key1", data_dir: data_dir)
      assert {:ok, "second"} = Reader.get(snapshot, "key2", data_dir: data_dir)
      assert {:ok, "third"} = Reader.get(snapshot, "key3", data_dir: data_dir)

      Engine.stop(name)
    end
  end

  describe "delete/2" do
    test "removes key from index", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      :ok = Engine.put(name, "key1", "value1")
      :ok = Engine.delete(name, "key1")

      {:ok, snapshot} = Engine.get_snapshot(name)
      assert :not_found = Reader.get(snapshot, "key1", data_dir: data_dir)

      Engine.stop(name)
    end

    test "deleting non-existent key is ok", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      assert :ok = Engine.delete(name, "nonexistent")

      Engine.stop(name)
    end
  end

  describe "snapshot/1" do
    test "creates numbered snapshot file", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      :ok = Engine.put(name, "key1", "value1")
      {:ok, snapshot} = Engine.snapshot(name)

      assert snapshot.snapshot_id == 1
      assert File.exists?(Path.join(data_dir, "snapshot_00001.zed.idx"))

      Engine.stop(name)
    end

    test "increments snapshot version", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      {:ok, s1} = Engine.snapshot(name)
      {:ok, s2} = Engine.snapshot(name)
      {:ok, s3} = Engine.snapshot(name)

      assert s1.snapshot_id == 1
      assert s2.snapshot_id == 2
      assert s3.snapshot_id == 3

      Engine.stop(name)
    end

    test "snapshot is immutable", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      :ok = Engine.put(name, "key1", "value1")
      {:ok, snapshot1} = Engine.snapshot(name)

      # Modify after snapshot
      :ok = Engine.put(name, "key1", "value2")
      :ok = Engine.put(name, "key2", "value3")

      # Snapshot1 should still have old values
      assert {:ok, "value1"} = Reader.get(snapshot1, "key1", data_dir: data_dir)
      assert :not_found = Reader.get(snapshot1, "key2", data_dir: data_dir)

      Engine.stop(name)
    end
  end

  describe "segment rotation" do
    test "rotates segment when size limit reached", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      # Very small segment size for testing
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name, max_segment_size: 200)

      # Write enough data to trigger rotation
      for i <- 1..10 do
        :ok = Engine.put(name, "key#{i}", String.duplicate("x", 50))
      end

      files = File.ls!(data_dir)
      segment_files = Enum.filter(files, &String.ends_with?(&1, ".zed"))
      assert length(segment_files) > 1

      Engine.stop(name)
    end

    test "data accessible after rotation", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name, max_segment_size: 200)

      for i <- 1..10 do
        :ok = Engine.put(name, "key#{i}", "value#{i}")
      end

      {:ok, snapshot} = Engine.get_snapshot(name)

      # All keys should be accessible
      for i <- 1..10 do
        expected_value = "value#{i}"
        {:ok, actual_value} = Reader.get(snapshot, "key#{i}", data_dir: data_dir)
        assert actual_value == expected_value
      end

      Engine.stop(name)
    end
  end

  describe "crash recovery" do
    test "recovers data after restart", %{data_dir: data_dir} do
      name1 = :"test_#{:rand.uniform(100000)}"
      {:ok, pid1} = Engine.start_link(data_dir: data_dir, name: name1)

      :ok = Engine.put(name1, "key1", "value1")
      :ok = Engine.put(name1, "key2", "value2")

      # Stop gracefully
      Engine.stop(name1)

      # Start new instance
      name2 = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid2} = Engine.start_link(data_dir: data_dir, name: name2)

      {:ok, snapshot} = Engine.get_snapshot(name2)
      assert {:ok, "value1"} = Reader.get(snapshot, "key1", data_dir: data_dir)
      assert {:ok, "value2"} = Reader.get(snapshot, "key2", data_dir: data_dir)

      Engine.stop(name2)
    end

    test "deleted keys stay deleted after restart", %{data_dir: data_dir} do
      name1 = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid1} = Engine.start_link(data_dir: data_dir, name: name1)

      :ok = Engine.put(name1, "key1", "value1")
      :ok = Engine.delete(name1, "key1")

      Engine.stop(name1)

      name2 = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid2} = Engine.start_link(data_dir: data_dir, name: name2)

      {:ok, snapshot} = Engine.get_snapshot(name2)
      assert :not_found = Reader.get(snapshot, "key1", data_dir: data_dir)

      Engine.stop(name2)
    end
  end

  describe "concurrent readers" do
    test "multiple readers can access snapshot simultaneously", %{data_dir: data_dir} do
      name = :"test_#{:rand.uniform(100000)}"
      {:ok, _pid} = Engine.start_link(data_dir: data_dir, name: name)

      for i <- 1..100 do
        :ok = Engine.put(name, "key#{i}", "value#{i}")
      end

      {:ok, snapshot} = Engine.get_snapshot(name)

      # Spawn multiple readers
      tasks = for _i <- 1..10 do
        Task.async(fn ->
          for j <- 1..100 do
            expected = "value#{j}"
            {:ok, actual} = Reader.get(snapshot, "key#{j}", data_dir: data_dir)
            assert actual == expected
          end
          :ok
        end)
      end

      # All should complete without error
      results = Task.await_many(tasks, 5000)
      assert Enum.all?(results, &(&1 == :ok))

      Engine.stop(name)
    end
  end
end
