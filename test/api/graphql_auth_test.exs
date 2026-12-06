# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.API.GraphQL.AuthTest do
  @moduledoc """
  Tests for GraphQL API authentication and authorization.

  Covers:
  - Unauthenticated requests are rejected for protected fields
  - Introspection is always public
  - login mutation is public
  - Session auth grants access
  - Phoenix.Token bearer auth grants access
  - OAuth2 client token with no user (client_credentials) is a guest (see graphql_client_token_gate_test.exs)

  Run with: just test extensions/bonfire_api_graphql/test/api/graphql_auth_test.exs
  """

  use Bonfire.API.MastoApiCase, async: true

  @moduletag :graphql

  @me_query "{ me { user { id } } }"
  @introspection_query "{ __schema { queryType { name } } }"
  @login_mutation """
  mutation {
    login(emailOrUsername: "test@example.com", password: "wrong") {
      token
    }
  }
  """

  defp graphql(conn, query) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/api/graphql", Jason.encode!(%{query: query}))
  end

  defp errors(conn) do
    conn
    |> Map.fetch!(:resp_body)
    |> Jason.decode!()
    |> Map.get("errors", [])
    |> Enum.map(&Map.get(&1, "message"))
  end

  defp data(conn, key) do
    conn
    |> Map.fetch!(:resp_body)
    |> Jason.decode!()
    |> get_in(["data", key])
  end

  describe "unauthenticated" do
    test "protected queries return needs_login", %{conn: conn} do
      resp = graphql(conn, @me_query)
      assert Enum.any?(errors(resp), &String.contains?(&1, "log in"))
      assert data(resp, "me") == nil
    end

    test "introspection is always accessible", %{conn: conn} do
      resp = graphql(conn, @introspection_query)
      assert data(resp, "__schema") != nil
    end

    test "login mutation is accessible", %{conn: conn} do
      # wrong credentials — but the mutation itself should not return needs_login
      resp = graphql(conn, @login_mutation)
      errs = errors(resp)
      refute "needs_login" in errs
    end
  end

  describe "session auth" do
    test "grants access to protected queries", %{conn: conn} do
      account = Bonfire.Me.Fake.fake_account!()
      user = Bonfire.Me.Fake.fake_user!(account)

      authed_conn =
        conn
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.put_session(:current_account_id, account.id)
        |> Plug.Conn.put_session(:current_user_id, user.id)

      resp = graphql(authed_conn, @me_query)
      refute Enum.any?(errors(resp), &String.contains?(&1, "log in"))
      assert get_in(data(resp, "me"), ["user", "id"]) == user.id
    end

    test "delete mutation removes the signed-in user's own post", %{conn: conn} do
      account = Bonfire.Me.Fake.fake_account!()
      user = Bonfire.Me.Fake.fake_user!(account)

      {:ok, post} =
        Bonfire.Posts.publish(
          current_user: user,
          post_attrs: %{post_content: %{html_body: "<p>to be deleted</p>"}},
          boundary: "public"
        )

      assert {:ok, _} = Bonfire.Posts.read(post.id, skip_boundary_check: true),
             "control: the post exists before the mutation"

      authed_conn =
        conn
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.put_session(:current_account_id, account.id)
        |> Plug.Conn.put_session(:current_user_id, user.id)

      resp = graphql(authed_conn, ~s|mutation { delete(contextId: "#{post.id}") { __typename } }|)

      assert errors(resp) == [], resp.resp_body

      assert {:error, _} = Bonfire.Posts.read(post.id, skip_boundary_check: true),
             "the post is gone after the mutation"
    end
  end

  describe "Phoenix.Token bearer auth" do
    test "grants access with a valid token", %{conn: conn} do
      account = Bonfire.Me.Fake.fake_account!()
      user = Bonfire.Me.Fake.fake_user!(account)
      token = Bonfire.API.GraphQL.Auth.token_new({account.id, user.character.username})

      authed_conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")

      resp = graphql(authed_conn, @me_query)
      refute Enum.any?(errors(resp), &String.contains?(&1, "log in"))
      assert get_in(data(resp, "me"), ["user", "id"]) == user.id
    end

    test "delete mutation with a token removes the token's user's own post", %{conn: conn} do
      account = Bonfire.Me.Fake.fake_account!()
      user = Bonfire.Me.Fake.fake_user!(account)
      token = Bonfire.API.GraphQL.Auth.token_new({account.id, user.character.username})

      {:ok, post} =
        Bonfire.Posts.publish(
          current_user: user,
          post_attrs: %{post_content: %{html_body: "<p>to be deleted</p>"}},
          boundary: "public"
        )

      resp =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> graphql(~s|mutation { delete(contextId: "#{post.id}") { __typename } }|)

      assert errors(resp) == [], resp.resp_body

      assert {:error, _} = Bonfire.Posts.read(post.id, skip_boundary_check: true),
             "the post is gone after the mutation"
    end

    test "a token stops working once the account's other sessions are revoked", %{conn: conn} do
      account = Bonfire.Me.Fake.fake_account!()
      user = Bonfire.Me.Fake.fake_user!(account)
      token = Bonfire.API.GraphQL.Auth.token_new({account.id, user.character.username})

      with_token = fn ->
        graphql(put_req_header(conn, "authorization", "Bearer #{token}"), @me_query)
      end

      # control: it works before the revocation
      assert get_in(data(with_token.(), "me"), ["user", "id"]) == user.id

      Process.sleep(5)
      {:ok, _} = Bonfire.Me.Accounts.revoke_other_sessions(account)
      Process.sleep(5)

      resp = with_token.()
      assert Enum.any?(errors(resp), &String.contains?(&1, "log in"))
      assert data(resp, "me") == nil

      # a token issued after the revocation works
      fresh = Bonfire.API.GraphQL.Auth.token_new({account.id, user.character.username})

      fresh_resp = graphql(put_req_header(conn, "authorization", "Bearer #{fresh}"), @me_query)
      assert get_in(data(fresh_resp, "me"), ["user", "id"]) == user.id
    end

    test "rejects an invalid token", %{conn: conn} do
      authed_conn =
        conn
        |> put_req_header("authorization", "Bearer notavalidtoken")

      resp = graphql(authed_conn, @me_query)
      assert Enum.any?(errors(resp), &String.contains?(&1, "log in"))
    end
  end
end
