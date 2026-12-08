defmodule Bonfire.API.GraphQL.Pagination do
  import Bonfire.Common.Config, only: [repo: 0]
  require Ecto.Query
  # `Config.get` is a macro
  require Bonfire.Common.Config
  require Logger

  def pagination_args_filter(args) do
    keyword_args = Keyword.new(args)
    Keyword.split(keyword_args, [:after, :before, :first, :last])
  end

  def connection_paginate(list, args, opts \\ [])

  # Handle error tuples (e.g., from unauthorized requests)
  def connection_paginate({:error, _reason} = error, _args, _opts) do
    error
  end

  def connection_paginate(
        %{
          edges: edges,
          page_info:
            %{
              end_cursor: end_cursor,
              start_cursor: start_cursor,
              # page_count: page_count, limit: limit,
              cursor_for_record_fun: cursor_for_record_fun
            } = page_info
        },
        _args,
        opts
      ) do
    {:ok,
     %{
       edges:
         build_edges(edges, Keyword.put(opts, :cursor_for_record_fun, cursor_for_record_fun)),
       page_info:
         Map.merge(page_info, %{
           # page_count == limit,
           has_next_page: not is_nil(end_cursor),
           has_previous_page: not is_nil(start_cursor)
         })
     }}
  end

  def connection_paginate(%Ecto.Query{} = query, args, opts) do
    # simple limit + offset
    Absinthe.Relay.Connection.from_query(
      query,
      opts[:repo_fun] || (&repo().all/1),
      relay_args(args),
      relay_opts()
    )
  end

  def connection_paginate(list, args, _opts) when is_list(list) do
    Absinthe.Relay.Connection.from_list(list, relay_args(args), relay_opts())
  end

  @doc """
  Resolves a Relay connection from an Ecto query: orders it by the id of its root schema, pages it (one query per page, cursors are offsets), and adds `pageInfo.totalCount` when the client selected it.

  `query` should already carry the user's boundaries, so only what the user may see is listed and counted.
  """
  def connection_paginate_with_count(%Ecto.Query{} = query, args, info, opts \\ []) do
    query = Ecto.Query.order_by(query, [root], asc: root.id)

    with {:ok, connection} <- connection_paginate(query, args, opts) do
      {:ok, maybe_add_total_count(connection, query, info)}
    end
  end

  @doc """
  Adds `total_count` to the `page_info` of a connection, but only when the client selected `pageInfo.totalCount`.

  `query` should be the same boundaried query that was paged, so only what the user may see is counted. Costs one `COUNT` query (ordering dropped), run only when `totalCount` was requested.
  """
  def maybe_add_total_count(%{page_info: page_info} = connection, %Ecto.Query{} = query, info) do
    if total_count_requested?(info) do
      total =
        query
        |> Ecto.Query.exclude(:order_by)
        |> repo().aggregate(:count)

      %{connection | page_info: Map.put(page_info, :total_count, total)}
    else
      connection
    end
  end

  defp total_count_requested?(info) do
    info
    |> Absinthe.Resolution.project()
    |> Enum.any?(fn
      %{name: "pageInfo", selections: selections} ->
        # the projector also follows fragments inside `pageInfo`
        {fields, _cache} =
          Absinthe.Resolution.Projector.project(
            selections,
            Absinthe.Schema.lookup_type(info.schema, :page_info),
            info.path,
            info.fields_cache,
            info
          )

        Enum.any?(fields, &(&1.name == "totalCount"))

      _ ->
        false
    end)
  end

  # Relay refuses a request with neither `first` nor `last`: use the configured default page size instead
  defp relay_args(args) do
    args = to_args_map(args)

    if Map.has_key?(args, :first) or Map.has_key?(args, :last) do
      args
    else
      Map.put(args, :first, Bonfire.Common.Config.get(:default_pagination_limit, 20))
    end
  end

  defp to_args_map(args) when is_map(args), do: args
  defp to_args_map(args) when is_list(args), do: Map.new(args)
  defp to_args_map(_), do: %{}

  # a `first` or `last` above the hard maximum is capped to it
  defp relay_opts, do: [max: Bonfire.Common.Config.get(:pagination_hard_max_limit, 500)]

  # TODO: unused, connection_paginate calls build_edges directly
  # defp build_cursors(items, opts \\ [])
  # defp build_cursors([], _), do: {[], nil, nil}
  #
  # defp build_cursors(items, opts) do
  #   edges = build_edges(items, opts)
  #   first = edges |> List.first() |> get_in([:cursor])
  #   last = edges |> List.last() |> get_in([:cursor])
  #   {edges, first, last}
  # end

  # defp build_edges(items, opts)
  defp build_edges([], _), do: []

  defp build_edges([item | items], opts) do
    edge = build_edge(item, opts)
    {edges, _} = do_build_cursors(items, [edge], edge[:cursor], opts)
    edges
  end

  defp do_build_cursors([], edges, last, _), do: {Enum.reverse(edges), last}

  defp do_build_cursors([item | rest], edges, _last, opts) do
    edge = build_edge(item, opts)
    do_build_cursors(rest, [edge | edges], edge[:cursor], opts)
  end

  defp build_edge({item, args}, opts) do
    args
    |> Enum.flat_map(fn
      {key, _} when key in [:node] ->
        Logger.warning("Ignoring additional #{key} provided on edge (overriding is not allowed)")
        []

      {key, val} ->
        [{key, val}]
    end)
    |> Enum.into(build_edge(item, opts))
  end

  defp build_edge(item, opts) do
    # opts
    # |> IO.inspect(label: "opts")

    cursor_for_record_fun = opts[:cursor_for_record_fun] || (&Bonfire.Common.Enums.id/1)

    item =
      if item_fun = opts[:item_prepare_fun] do
        item_fun.(item)
        # |> IO.inspect(label: "item1")
      else
        item
        # |> IO.inspect(label: "item2")
      end

    %{
      node: item,
      cursor: cursor_for_record_fun.(item)
    }
  end

  def page(
        queries,
        schema,
        cursor_fn,
        %{} = page_opts,
        base_filters,
        data_filters,
        count_filters
      )
      when is_atom(queries) and
             is_atom(schema) and
             is_function(cursor_fn, 1) and
             is_list(base_filters) and
             is_list(data_filters) and
             is_list(count_filters) do
    # queries_args = [schema, page_opts, base_filters, data_filters, count_filters]
    base_q = apply(queries, :query, [schema, base_filters])
    data_q = apply(queries, :filter, [base_q, data_filters])
    count_q = apply(queries, :filter, [base_q, count_filters])

    with {:ok, [data, counts]} <-
           repo().transact_many(all: data_q, count: count_q) do
      {:ok, Bonfire.API.GraphQL.Page.new(data, counts, cursor_fn, page_opts)}
    end
  end

  def page_all(
        queries,
        schema,
        cursor_fn,
        %{} = page_opts,
        base_filters,
        data_filters,
        count_filters
      )
      when is_atom(queries) and
             is_atom(schema) and
             is_function(cursor_fn, 1) and
             is_list(base_filters) and
             is_list(data_filters) and
             is_list(count_filters) do
    queries_args = [
      schema,
      page_opts,
      base_filters,
      data_filters,
      count_filters
    ]

    {data_q, count_q} = apply(queries, :queries, queries_args)

    with {:ok, [data, counts]} <-
           repo().transact_many(all: data_q, all: count_q) do
      {:ok, Bonfire.API.GraphQL.Page.new(data, counts, cursor_fn, page_opts)}
    end
  end

  def pages(
        queries,
        schema,
        cursor_fn,
        group_fn,
        page_opts,
        base_filters,
        data_filters,
        count_filters
      )
      when is_atom(queries) and
             is_atom(schema) and
             is_function(cursor_fn, 1) and
             is_function(group_fn, 1) and
             is_list(base_filters) and
             is_list(data_filters) and
             is_list(count_filters) do
    queries_args = [
      schema,
      page_opts,
      base_filters,
      data_filters,
      count_filters
    ]

    {data_q, count_q} = apply(queries, :queries, queries_args)

    with {:ok, [data, counts]} <-
           repo().transact_many(all: data_q, all: count_q) do
      {:ok,
       Bonfire.API.GraphQL.Pages.new(
         data,
         counts,
         cursor_fn,
         group_fn,
         page_opts
       )}
    end
  end
end
