defmodule Bonfire.API.GraphQL.PaginationTest do
  use Bonfire.API.MastoApiCase, async: true

  import ExUnit.CaptureLog
  import Ecto.Query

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
end
