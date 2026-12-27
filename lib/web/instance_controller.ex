defmodule Bonfire.API.MastoCompatible.InstanceController do
  use Bonfire.UI.Common.Web, :controller
  use Bonfire.Common.Config
  # TODO: move to extension

  alias Bonfire.API.MastoCompatible.InstanceAdapter

  # the adapter is in `bonfire_federate_activitypub`, which may be absent or disabled: then there is no such page
  defp with_instance_adapter(conn, fun) do
    if adapter = Bonfire.Common.Extend.maybe_module(InstanceAdapter) do
      json(conn, fun.(adapter))
    else
      conn
      |> put_status(:not_found)
      |> json(%{error: "Record not found"})
    end
  end

  def show(conn, _) do
    with_instance_adapter(conn, fn adapter ->
      Bonfire.Common.URIs.base_uri(conn)
      |> adapter.show()
    end)
  end

  def show_v2(conn, _) do
    with_instance_adapter(conn, fn adapter ->
      Bonfire.Common.URIs.base_uri(conn)
      |> adapter.show_v2()
    end)
  end

  @doc """
  Returns custom emojis available on this instance.
  GET /api/v1/custom_emojis
  """
  def custom_emojis(conn, _params) do
    with_instance_adapter(conn, & &1.custom_emojis())
  end

  @doc """
  Returns available CSS themes for the web UI.
  GET /api/v1/accounts/themes

  Bonfire uses Tailwind/DaisyUI with dynamic theming, so we return an empty array
  since client apps don't need this for their own styling.
  """
  def themes(conn, _params) do
    json(conn, [])
  end

  @peers_query "query { peers: knownInstances }"

  @doc "GET /api/v1/instance/peers: the known instances' domains, read through GraphQL (masto-live-fixes decision 10)."
  def peers(conn, _params) do
    case Bonfire.API.MastoCompat.Helpers.run_query(@peers_query, conn.assigns[:current_user]) do
      {:ok, %{data: %{peers: peers}}} when is_list(peers) -> json(conn, peers)
      {:ok, %{errors: errors}} -> Bonfire.API.GraphQL.RestAdapter.error_fn(errors, conn)
      other -> Bonfire.API.GraphQL.RestAdapter.error_fn(other, conn)
    end
  end

  @doc "GET /api/v2/filters: Bonfire has no filters yet; an empty list lets Phanpy and Elk start (masto-live-fixes decision 11)."
  def filters(conn, _params), do: json(conn, [])

  @doc "GET /api/v1/announcements: Bonfire has no announcements yet; an empty list lets Phanpy and Elk start (masto-live-fixes decision 11)."
  def announcements(conn, _params), do: json(conn, [])

  @doc "GET /api/v1/endorsements and /api/v1/accounts/:id/endorsements: Bonfire has no featured accounts; an empty list stops Mastodon iOS showing a 404 on every profile."
  def endorsements(conn, _params), do: json(conn, [])

  @doc "GET /api/v1/instance/translation_languages: Bonfire has no translation service yet; Mastodon iOS asks at launch and decodes a map of source to target languages, so the empty answer is an object (masto-api-json-404 decision 2)."
  def translation_languages(conn, _params), do: json(conn, %{})

  @doc "GET /api/v1/instance/extended_description: the code of conduct, which Mastodon apps show under \"About this server\" (masto-instance-about decision 4)."
  def extended_description(conn, _params),
    do: with_instance_adapter(conn, & &1.extended_description())
end
