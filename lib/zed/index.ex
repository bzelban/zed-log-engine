defmodule Zed.Index do
  @moduledoc """
  In-memory index for ZED Storage Engine.

  Index entry: key => {segment_id, offset, size}
  - segment_id: integer, segment file number
  - offset: byte offset within segment file (header included)
  - size: total record size in bytes
  """

  @type entry :: {segment_id :: non_neg_integer(), offset :: non_neg_integer(), size :: non_neg_integer()}
  @type t :: %{binary() => entry()}

  @doc """
  Creates a new empty index.
  """
  @spec new() :: t()
  def new, do: %{}

  @doc """
  Adds or updates an entry in the index.
  """
  @spec put(t(), binary(), non_neg_integer(), non_neg_integer(), non_neg_integer()) :: t()
  def put(index, key, segment_id, offset, size) do
    Map.put(index, key, {segment_id, offset, size})
  end

  @doc """
  Removes an entry from the index.
  """
  @spec delete(t(), binary()) :: t()
  def delete(index, key) do
    Map.delete(index, key)
  end

  @doc """
  Looks up an entry in the index.
  """
  @spec lookup(t(), binary()) :: {:ok, entry()} | :not_found
  def lookup(index, key) do
    case Map.fetch(index, key) do
      {:ok, entry} -> {:ok, entry}
      :error -> :not_found
    end
  end

  @doc """
  Returns the number of entries in the index.
  """
  @spec size(t()) :: non_neg_integer()
  def size(index), do: map_size(index)

  @doc """
  Returns all entries as a list of {key, entry} tuples.
  """
  @spec entries(t()) :: [{binary(), entry()}]
  def entries(index), do: Map.to_list(index)

  @doc """
  Merges another index into this one.
  Later entries override earlier ones.
  """
  @spec merge(t(), t()) :: t()
  def merge(index1, index2) do
    Map.merge(index1, index2)
  end
end
