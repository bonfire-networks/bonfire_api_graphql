# Bonfire.Common.Config.require_extension_config!(:bonfire_api_graphql)
defmodule Bonfire.API.GraphQL do
  @moduledoc "./README.md" |> File.stream!() |> Enum.drop(1) |> Enum.join()

  alias Absinthe.Resolution
  alias Bonfire.API.GraphQL.Page
  alias Bonfire.Common.Enums
  import Bonfire.Common.Repo.Utils, only: [match_admin: 0]

  @doc "The nodes of a Relay connection result (a map with `:edges`, as returned by a client query), or an empty list for nil or anything else."
  def connection_nodes(%{edges: edges}) when is_list(edges) do
    for %{node: node} <- edges, do: node
  end

  def connection_nodes(_), do: []

  def reverse_path(info) do
    Enum.reverse(Resolution.path(info))
  end

  @doc "Are we in a list (recursively)?"
  def in_list?(%{context: %{schema: _schema}} = info),
    do: Enum.any?(Resolution.path(info), &is_integer/1)

  # "If we're not actually going through Absinthe, assume not"
  def in_list?(_), do: false

  @doc "How many lists are we in (recursively)?"
  def list_depth(%{context: %{schema: _schema}} = info),
    do: Enums.count_where(Resolution.path(info), &is_integer/1)

  # "If we're not actually going through Absinthe, assume top level"
  def list_depth(_), do: 0

  def parent_name(resolution) do
    resolution.path
  end

  def wanted(resolution, path \\ [])

  def wanted(%Resolution{} = info, path) do
    Resolution.project(info)
    |> reproject(path)
    |> Enum.map(& &1.schema_node.identifier)
  end

  def admin_or_not_permitted(info), do: admin_or(info, &not_permitted/0)

  def admin_or_empty_page(info), do: admin_or(info, &empty_page/0)

  def admin_or(%{context: %{current_user: current_user}} = _info, value) do
    case current_user do
      match_admin() -> {:ok, current_user}
      _ -> lazy(value)
    end
  end

  def admin_or(_, value) do
    value
  end

  def equals_or(l, r, good, bad), do: lazy_bool_or(l == r, good, bad)

  def equals_or_not_permitted(l, r), do: equals_or(l, r, :ok, &empty_page/0)

  def not_in_list_or(info, value),
    do: lazy_bool_or(not in_list?(info), :ok, value)

  def not_in_list_or_empty_page(info), do: not_in_list_or(info, &empty_page/0)

  def is_authenticated(%{context: %{current_account_id: current_account_id}})
      when is_binary(current_account_id),
      do: :ok

  def is_authenticated(%{context: %{current_user: %{id: id}}})
      when is_binary(id),
      do: :ok

  def is_authenticated(_), do: not_logged_in()

  def current_account(%{accounted: %{account: account}}), do: account

  def current_account(%{
        context: %{current_account: %{id: id} = current_account}
      })
      when is_binary(id),
      do: current_account

  def current_account(%{context: %{current_account_id: current_account_id}})
      when is_binary(current_account_id),
      do: Bonfire.API.GraphQL.Auth.account_by(current_account_id)

  def current_account(_), do: nil

  def current_user(%{context: context}), do: current_user(context)
  def current_user(%{__context__: context}), do: current_user(context)

  def current_user(%{current_user: %{id: id} = current_user})
      when is_binary(id),
      do: current_user

  def current_user(%{
        current_account_id: current_account_id,
        current_user_id: current_user_id
      })
      when is_binary(current_account_id) and is_binary(current_user_id),
      do: Bonfire.API.GraphQL.Auth.user_by(current_user_id, current_account_id)

  def current_user(%{
        current_account_id: current_account_id,
        current_username: current_username
      })
      when is_binary(current_account_id) and is_binary(current_username),
      do: Bonfire.API.GraphQL.Auth.user_by(current_username, current_account_id)

  # def current_user(debug), do: IO.inspect(current_user_debug: debug)
  def current_user(_), do: nil

  def current_user_or(info, value), do: lazy_or(current_user(info), value)

  def current_user_or_empty_page(info), do: current_user_or(info, &empty_page/0)

  def current_user_or_not_logged_in(info),
    do: current_user_or(info, &not_logged_in/0)

  def current_user_or_not_found(info), do: current_user_or(info, &not_found/0)

  defp lazy_or(nil, lazy), do: lazy(lazy)
  defp lazy_or(value, _), do: {:ok, value}

  defp lazy_bool_or(false, _good, bad), do: lazy(bad)
  defp lazy_bool_or(true, good, _bad), do: lazy(good)

  defp lazy(lazy) when is_function(lazy, 0), do: lazy(lazy.())
  defp lazy(:ok), do: :ok
  defp lazy({:ok, value}), do: {:ok, value}
  defp lazy({:error, value}), do: {:error, value}
  defp lazy(value), do: {:ok, value}

  def guest_only(%{} = info) do
    case current_user(info) do
      nil -> :ok
      _user -> not_permitted()
    end
  end

  def reproject(projection, []), do: projection

  def reproject(projection, [key | keys]) do
    case Enum.find(projection, &(&1.schema_node.identifier == key)) do
      nil -> []
      node -> reproject(node.selections, keys)
    end
  end

  def full_page_opts(attrs, cursor_validators, opts \\ %{}) do
    with {:ok, page_opts} <- limit_page_opts(attrs, opts) do
      case attrs do
        %{before: b, after: a} when not is_nil(b) and not is_nil(a) ->
          {:error, %{message: "May not provide both before and after"}}

        %{after: a} when not is_nil(a) ->
          if validate_cursor(cursor_validators, a),
            do: {:ok, Map.put(page_opts, :after, a)},
            else: {:error, %{message: "Bad after cursor"}}

        %{before: b} when not is_nil(b) ->
          if validate_cursor(cursor_validators, b),
            do: {:ok, Map.put(page_opts, :before, b)},
            else: {:error, %{message: "Bad before cursor"}}

        %{} ->
          {:ok, page_opts}
      end
    end
  end

  @max_limit 100
  @min_limit 1
  @default_limit 25

  def limit_page_opts(attrs, opts \\ %{}) do
    max = Map.get(opts, :max_limit, @max_limit)
    min = Map.get(opts, :min_limit, @min_limit)
    default = Map.get(opts, :default_limit, @default_limit)
    limit = Map.get(attrs, :limit, default)

    if limit < min or limit > max do
      {:error, %{message: "Bad limit, must be between #{min} and #{max}"}}
    else
      {:ok, %{limit: limit}}
    end
  end

  def empty_page(), do: Page.new([], 0, & &1, %{})

  def invalid_credential(), do: {:error, :invalid_credentials}

  def not_logged_in(), do: {:error, :needs_login}

  def not_permitted(what \\ "to do this"), do: {:error, Bonfire.Fail.fail(:unauthorized, what)}

  def not_found(), do: {:error, :not_found}

  def cast_ulid(str) when is_binary(str) do
    with :error <- Needle.UID.cast(str), do: not_found()
  end

  def cast_ulid(_), do: not_found()

  def cast_posint(int) when is_integer(int) and int > 0, do: {:ok, int}
  def cast_posint(_), do: not_found()

  def cast_nonnegint(int) when is_integer(int) and int >= 0, do: {:ok, int}
  def cast_nonnegint(_), do: not_found()

  def cast_int_ulid_id([int, ulid]) when is_integer(int) and is_binary(ulid) do
    with :error <- Needle.UID.cast(ulid), do: not_found()
  end

  def cast_int_ulid_id(_), do: not_found()

  def validate_cursor([], []), do: :ok

  def validate_cursor([p | ps], [v | vs]) do
    if predicated(p, v),
      do: validate_cursor(ps, vs),
      else: not_found()
  end

  def validate_cursor(_, _), do: not_found()

  def parse_cool_scalar(%Absinthe.Blueprint.Input.String{
        schema_node: %Absinthe.Type.Scalar{name: "URI"},
        value: v
      }),
      do: {:ok, v}

  def parse_cool_scalar(%Absinthe.Blueprint.Input.String{
        schema_node: %Absinthe.Type.NonNull{of_type: %Absinthe.Type.Scalar{name: "URI"}},
        value: v
      }),
      do: {:ok, v}

  def parse_cool_scalar(value), do: {:ok, value}

  def serialize_cool_scalar(%{value: value}), do: value
  def serialize_cool_scalar(value), do: value

  @doc "Combine per-query data filters with any filters injected by the API info context"
  def fetch_data_filters(fetch_function_filters \\ [], info) do
    api_query_filters = for {k, v} <- Map.get(info, :data_filters, %{}), into: [], do: {k, v}
    [api_query_filters ++ fetch_function_filters]
  end

  def predicated(fun) when is_function(fun, 1), do: &predicate_result(fun.(&1))

  def predicated(fun, arg) when is_function(fun, 1),
    do: predicate_result(fun.(arg))

  # def predicated(fun) when is_function(fun, 2), do: &predicate_result(fun.(&1, &2))
  # def predicated(fun) when is_function(fun, 3), do: &predicate_result(fun.(&1, &2, &3))

  defp predicate_result(true), do: true
  defp predicate_result(:ok), do: true
  defp predicate_result({:ok, _}), do: true
  defp predicate_result(false), do: false
  defp predicate_result(:error), do: false
  defp predicate_result({:error, _}), do: false
end
