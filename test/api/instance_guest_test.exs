# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.API.MastoApi.InstanceGuestTest do
  @moduledoc """
  Instance info without a token: apps read it before login (Ice Cubes shows the instance's name on its add-account screen), and Mastodon serves both endpoints publicly, as Bonfire already does for `/api/v2/instance` (live testing, masto-live-fixes step 1).

  Run with: just test extensions/bonfire_api_graphql/test/api/instance_guest_test.exs
  """

  use Bonfire.API.MastoApiCase, async: true

  import Bonfire.API.MastoCompat.Test.MastoSchema

  @moduletag :masto_api

  test "a guest reads /api/v1/instance", %{conn: conn} do
    response = get_json(conn, "/api/v1/instance")

    assert is_binary(response["uri"])
    assert is_binary(response["version"])
  end

  # Phanpy streams only when instance info names a streaming URL
  test "/api/v1/instance advertises the instance's ws(s) origin as urls.streaming_api", %{
    conn: conn
  } do
    streaming = get_json(conn, "/api/v1/instance")["urls"]["streaming_api"]

    assert_streaming_origin(streaming)
  end

  test "/api/v2/instance advertises the same origin as configuration.urls.streaming, or none without the socket",
       %{conn: conn} do
    v1 = get_json(conn, "/api/v1/instance")["urls"]["streaming_api"]
    v2 = get_json(conn, "/api/v2/instance")["configuration"]["urls"]["streaming"]

    if Bonfire.API.MastoCompatible.InstanceAdapter.streaming_mounted?() do
      assert v2 == v1
    else
      assert v2 == nil
    end
  end

  # The types the instance refuses (no sanitiser here, so no SVG) must not be advertised
  test "/api/v2/instance lists the accepted upload types, not the ones dropped at boot", %{
    conn: conn
  } do
    advertised =
      get_json(conn, "/api/v2/instance")["configuration"]["media_attachments"][
        "supported_mime_types"
      ]

    require Bonfire.Common.Config
    accepted = Bonfire.Common.Config.get_ext(:bonfire_files, :all_allowed_media_types)

    refute "image/svg+xml" in accepted
    refute "image/svg+xml" in advertised
    # JPEG is only accepted where a tool can resize it
    assert "image/jpeg" in advertised == Bonfire.Files.MediaEdit.capabilities().resize
    assert Enum.sort(advertised) == Enum.sort(accepted)
  end

  test "/api/v1/instance passes the V1Instance client checks", %{conn: conn} do
    conn
    |> get_json("/api/v1/instance")
    |> assert_masto_entity("V1Instance")
  end

  # Ice Cubes calls it at start, and it answered 404 (live testing, masto-live-fixes step 3)
  test "a guest reads /api/v1/instance/peers: the known instances' domains", %{conn: conn} do
    host = "peer-#{System.unique_integer([:positive])}.example"
    Bonfire.Federate.ActivityPub.Instances.get_or_create("https://#{host}/users/someone")

    peers = get_json(conn, "/api/v1/instance/peers")

    assert Enum.all?(peers, &is_binary/1)
    assert host in peers
  end

  # Mastodon leaves suspended domains out of peers; the list showed instances the admin had blocked (code review of masto-live-fixes)
  test "a ghosted or silenced instance is not among the peers", %{conn: conn} do
    suffix = System.unique_integer([:positive])
    kept = "kept-#{suffix}.example"
    ghosted = "ghosted-#{suffix}.example"
    silenced = "silenced-#{suffix}.example"

    Bonfire.Federate.ActivityPub.Instances.get_or_create("https://#{kept}/users/someone")

    for {host, type} <- [{ghosted, :ghost}, {silenced, :silence}] do
      {:ok, peer} =
        Bonfire.Federate.ActivityPub.Instances.get_or_create("https://#{host}/users/someone")

      # as instance_ghost_feeds_instance_wide_test.exs blocks an instance
      Bonfire.Boundaries.Blocks.block(peer, type,
        scope: :instance_wide,
        skip_boundary_check: true
      )
    end

    peers = get_json(conn, "/api/v1/instance/peers")

    assert kept in peers
    refute ghosted in peers
    refute silenced in peers
  end

  test "a peer with no instance circle is among the hostnames" do
    host = "nocircle-#{System.unique_integer([:positive])}.example"

    {1, _} =
      Bonfire.Common.Config.repo().insert_all(
        Bonfire.Data.ActivityPub.Peer,
        [
          %{
            id: Needle.UID.generate(Bonfire.Data.ActivityPub.Peer),
            ap_base_uri: "https://#{host}",
            display_hostname: host
          }
        ]
      )

    assert host in Bonfire.Federate.ActivityPub.Instances.list_unblocked_hostnames()
  end

  test "list_unblocked_hostnames sends no host list as query parameters" do
    suffix = System.unique_integer([:positive])

    for i <- 1..12 do
      Bonfire.Federate.ActivityPub.Instances.get_or_create(
        "https://bulk-#{suffix}-#{i}.example/users/someone"
      )
    end

    table = :ets.new(:peers_query_params, [:public])
    test_pid = self()
    handler_id = "peers-query-params-#{suffix}"
    repo_event = Bonfire.Common.Config.repo().config()[:telemetry_prefix] ++ [:query]

    :telemetry.attach(
      handler_id,
      repo_event,
      fn _event, _measurements, md, _config ->
        callers = [self() | Process.get(:"$callers") || []]

        if test_pid in callers do
          :ets.insert(
            table,
            {System.unique_integer(), length(List.flatten(List.wrap(md[:params])))}
          )
        end
      end,
      nil
    )

    try do
      hosts = Bonfire.Federate.ActivityPub.Instances.list_unblocked_hostnames()
      assert length(hosts) >= 12

      max_params = :ets.tab2list(table) |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)
      assert max_params <= 10
    after
      :telemetry.detach(handler_id)
    end
  end

  # "Who can see the list of local users?" also gates peers: who reads the list with each value of it, everyone else gets a 404
  @peers_readers [
    guests: [:guest, :member, :admin],
    users: [:member, :admin],
    admins: [:admin],
    nobody: [],
    # not set at all, with open federation
    unset: [:guest, :member, :admin],
    unset_in_allowlist_mode: []
  ]

  for {setting, readers} <- @peers_readers, viewer <- [:guest, :member, :admin] do
    expected = if viewer in readers, do: "reads the peers", else: "gets a 404 for the peers"

    test "show_to #{setting}: #{viewer} #{expected}", %{conn: conn} do
      conn = as_viewer(conn, unquote(viewer))
      set_peers_visibility(unquote(setting))

      host = "peer-#{System.unique_integer([:positive])}.example"
      Bonfire.Federate.ActivityPub.Instances.get_or_create("https://#{host}/users/someone")

      if unquote(viewer in readers) do
        assert host in get_json(conn, "/api/v1/instance/peers")
      else
        # refusing is an expected answer, so nothing is logged as an error
        log =
          ExUnit.CaptureLog.capture_log([level: :error], fn ->
            assert %{"error" => "Not Found"} =
                     conn
                     |> put_req_header("accept", "application/json")
                     |> get("/api/v1/instance/peers")
                     |> json_response(404)
          end)

        refute log =~ "Not Found"
      end
    end
  end

  # for this test process only
  defp set_peers_visibility(:unset), do: :ok

  defp set_peers_visibility(:unset_in_allowlist_mode),
    do: Process.put(:federating, :allowlist_only)

  defp set_peers_visibility(value),
    do: Process.put([:bonfire_ui_me, Bonfire.UI.Me.UsersDirectoryLive, :show_to], value)

  defp as_viewer(conn, :guest), do: conn

  defp as_viewer(conn, viewer) do
    account = Bonfire.Me.Fake.fake_account!()

    user =
      case viewer do
        :member -> Bonfire.Me.Fake.fake_user!(account)
        :admin -> fake_admin!(account)
      end

    masto_api_conn(conn, user: user, account: account)
  end

  test "a guest reads /api/v1/custom_emojis", %{conn: conn} do
    response = get_json(conn, "/api/v1/custom_emojis")

    assert is_list(response)
  end

  defp get_json(conn, path) do
    conn
    |> put_req_header("accept", "application/json")
    |> get(path)
    |> json_response(200)
  end

  defp assert_streaming_origin(url) do
    uri = URI.parse(url)

    assert uri.scheme in ["ws", "wss"]
    assert uri.host == Bonfire.Common.URIs.base_uri().host
    assert uri.port == Bonfire.Common.URIs.base_uri().port
    assert uri.path in [nil, ""]
  end
end
