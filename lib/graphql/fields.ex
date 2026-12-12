# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.API.GraphQL.Fields do
  @enforce_keys ~w(data)a
  defstruct @enforce_keys

  alias Bonfire.Common.Enums
  alias Bonfire.API.GraphQL.Fields

  @type t :: %Fields{data: map}

  @doc "Creates a new Fields from the data and a grouping function"
  @spec new(data :: [term], group_fn :: (term -> term)) :: t
  @spec new(
          data :: [term],
          group_fn :: (term -> term),
          map_fn :: (term -> term)
        ) :: t
  def new(data, group_fn) when is_list(data) and is_function(group_fn, 1) do
    %Fields{data: Enums.group(data, group_fn)}
  end

  def new(data, group_fn, nil), do: new(data, group_fn)

  def new(data, group_fn, map_fn)
      when is_list(data) and is_function(group_fn, 1) and
             (is_function(map_fn, 1) or is_nil(map_fn)) do
    data = Enums.group_map(data, &{group_fn.(&1), map_fn.(&1)})
    %Fields{data: data}
  end

  @doc "Creates a new Fields where each key holds the list of all its items, for a parent with many children. `new/2` instead requires one item per key"
  @spec new_grouped(data :: [term], group_fn :: (term -> term)) :: t
  def new_grouped(data, group_fn) when is_list(data) and is_function(group_fn, 1) do
    %Fields{data: Enum.group_by(data, group_fn)}
  end

  @doc "Merges several Fields into one: the lists under the same key are joined in order"
  @spec merge([t]) :: t
  def merge(fields_list) when is_list(fields_list) do
    data =
      Enum.reduce(fields_list, %{}, fn %Fields{data: data}, acc ->
        Map.merge(acc, data, fn _key, left, right -> left ++ right end)
      end)

    %Fields{data: data}
  end

  @doc """
  Returns the result corresponding to the given key, or the given default (or nil).
  """
  @spec get(fields :: t, key :: term) :: term
  @spec get(fields :: t, key :: term, default :: term) :: term
  def get(fields, key, default \\ nil)

  def get(%Fields{data: data}, %{id: key}, default) do
    {:ok, Map.get(data, key, default)}
  end

  def get(%Fields{data: data}, key, default) do
    {:ok, Map.get(data, key, default)}
  end

  @doc """
  Returns a post-batch callback function which calls get with the
  provided key and optional default value (or nil).
  """
  @spec getter(key :: term) :: (%{term => term} -> term)
  @spec getter(key :: term, default :: term) :: (%{term => term} -> term)
  def getter(key, default \\ nil) do
    fn fields -> get(fields, key, default) end
  end
end
