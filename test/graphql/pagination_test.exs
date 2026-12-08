defmodule Bonfire.API.GraphQL.PaginationTest do
  use Bonfire.API.MastoApiCase, async: true

  import ExUnit.CaptureLog
  import Ecto.Query
  # `Config.get` is a macro
  require Bonfire.Common.Config

  alias Bonfire.API.GraphQL.Pagination

  @moduletag :graphql

  defp page_of(edges, cursor_fun) do
    %{
      edges: edges,
      page_info: %{start_cursor: "start", end_cursor: "end", cursor_for_record_fun: cursor_fun}
    }
  end

  test "an edge carrying :node is logged and dropped" do
    item = %{id: Needle.UID.generate()}
    page = page_of([{item, [node: :other, score: 1]}], & &1.id)

    log =
      capture_log(fn ->
        assert {:ok, %{edges: [edge]}} = Pagination.connection_paginate(page, %{})
        assert edge.score == 1, "control: the other keys of the edge are kept"
        assert edge.node == item, "the edge's own node is not overridden"
      end)

    assert log =~ "Ignoring additional node"
  end

  test "edges without a cursor fun use the id as cursor" do
    item = %{id: Needle.UID.generate()}

    assert {:ok, %{edges: [%{node: ^item, cursor: cursor}]}} =
             Pagination.connection_paginate(page_of([item], nil), %{})

    assert cursor == item.id
  end

  test "an Ecto query is paged with the configured repo" do
    account = Bonfire.Me.Fake.fake_account!()
    query = from(a in Bonfire.Data.Identity.Account, where: a.id == ^account.id)

    assert {:ok, %{edges: [%{node: control}]}} =
             Pagination.connection_paginate(query, %{first: 10}, repo_fun: &repo().all/1)

    assert control.id == account.id, "control: the query pages when given a repo fun"

    assert {:ok, %{edges: [%{node: node}]}} = Pagination.connection_paginate(query, %{first: 10})
    assert node.id == account.id
  end

  defp repo, do: Bonfire.Common.Config.repo()

  describe "a page size when the client gives none" do
    # the test config sets `default_pagination_limit` to 2 and `pagination_hard_max_limit` to 20
    test "a list without first or last gets the default page size" do
      assert {:ok, %{edges: edges, page_info: %{has_next_page: true}}} =
               Pagination.connection_paginate(Enum.to_list(1..5), %{})

      assert length(edges) == Bonfire.Common.Config.get(:default_pagination_limit)
      assert length(edges) == 2

      assert {:ok, %{edges: [_, _, _]}} =
               Pagination.connection_paginate(Enum.to_list(1..5), %{first: 3}),
             "control: an explicit first is kept"
    end

    test "an Ecto query without first or last gets the default page size" do
      accounts = for _ <- 1..3, do: Bonfire.Me.Fake.fake_account!()
      ids = Enum.map(accounts, & &1.id)
      query = from(a in Bonfire.Data.Identity.Account, where: a.id in ^ids)

      assert {:ok, %{edges: [_, _], page_info: %{has_next_page: true}}} =
               Pagination.connection_paginate(query, %{})

      assert {:ok, %{edges: [_, _, _]}} = Pagination.connection_paginate(query, %{first: 3}),
             "control: an explicit first is kept"
    end

    test "a first above the hard maximum is capped" do
      assert {:ok, %{edges: edges}} =
               Pagination.connection_paginate(Enum.to_list(1..30), %{first: 50})

      assert length(edges) == Bonfire.Common.Config.get(:pagination_hard_max_limit)
      assert length(edges) == 20

      assert {:ok, %{edges: edges}} =
               Pagination.connection_paginate(Enum.to_list(1..30), %{first: 20})

      assert length(edges) == 20, "control: a first at the maximum is kept"
    end
  end

  defmodule TotalCountSchema do
    use Absinthe.Schema

    query do
      field :accounts, :account_connection do
        arg(:ids, list_of(:string))

        resolve(fn %{ids: ids}, info ->
          query = Ecto.Query.from(a in Bonfire.Data.Identity.Account, where: a.id in ^ids)

          {:ok, connection} =
            Bonfire.API.GraphQL.Pagination.connection_paginate(query, %{first: 1})

          {:ok, Bonfire.API.GraphQL.Pagination.maybe_add_total_count(connection, query, info)}
        end)
      end
    end

    object :account_connection do
      field(:page_info, non_null(:page_info))
      field(:edges, list_of(:account_edge))
    end

    object :account_edge do
      field(:cursor, :string)
    end

    object :page_info do
      field(:has_next_page, :boolean)
      field(:total_count, :integer)
    end
  end

  describe "maybe_add_total_count/3" do
    setup do
      {:ok, ids: for(_ <- 1..3, do: Bonfire.Me.Fake.fake_account!().id)}
    end

    test "counts the whole query, not just the page, when totalCount is requested", %{ids: ids} do
      assert {:ok,
              %{data: %{"accounts" => %{"edges" => [_], "pageInfo" => %{"totalCount" => 3}}}}} =
               Absinthe.run(
                 "query($ids: [String]) { accounts(ids: $ids) { edges { cursor } pageInfo { totalCount } } }",
                 TotalCountSchema,
                 variables: %{"ids" => ids}
               )
    end

    test "counts when totalCount is requested through a fragment", %{ids: ids} do
      assert {:ok, %{data: %{"accounts" => %{"pageInfo" => %{"totalCount" => 3}}}}} =
               Absinthe.run(
                 "query($ids: [String]) { accounts(ids: $ids) { pageInfo { ...P } } } fragment P on PageInfo { totalCount }",
                 TotalCountSchema,
                 variables: %{"ids" => ids}
               )
    end

    test "leaves the connection alone when totalCount is not requested", %{ids: ids} do
      assert {:ok, %{data: %{"accounts" => %{"pageInfo" => %{"hasNextPage" => true}}}}} =
               Absinthe.run(
                 "query($ids: [String]) { accounts(ids: $ids) { pageInfo { hasNextPage } } }",
                 TotalCountSchema,
                 variables: %{"ids" => ids}
               )
    end
  end
end
