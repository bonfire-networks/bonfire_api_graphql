if Application.compile_env(:bonfire_api_graphql, :modularity) != :disabled do
  defmodule Bonfire.API.MastoCompatible.MarkersController do
    @moduledoc "Mastodon-compatible markers API for tracking timeline reading positions."

    use Bonfire.UI.Common.Web, :controller

    alias Bonfire.API.GraphQL.RestAdapter
    alias Bonfire.Social.Markers

    @doc "GET /api/v1/markers"
    def index(conn, params) do
      case conn.assigns[:current_user] do
        nil ->
          RestAdapter.error_fn({:error, :unauthorized}, conn)

        current_user ->
          timelines = requested_timelines(params)

          RestAdapter.json(
            conn,
            maybe_apply(Markers, :get, [current_user, timelines], fallback_return: %{})
          )
      end
    end

    @doc "POST /api/v1/markers"
    def create(conn, params) do
      case conn.assigns[:current_user] do
        nil ->
          RestAdapter.error_fn({:error, :unauthorized}, conn)

        _current_user ->
          markers = maybe_module(Markers)
          timelines = if markers, do: markers.valid_timelines(), else: []

          result =
            timelines
            |> Enum.reduce(%{}, fn timeline, acc ->
              case params[timeline] do
                %{"last_read_id" => id} when is_binary(id) and id != "" ->
                  case markers.save(conn.assigns, timeline, id) do
                    {:ok, marker} -> Map.put(acc, timeline, marker)
                    _ -> acc
                  end

                _ ->
                  acc
              end
            end)

          if result == %{} and marker_params_present?(params) do
            # all requested markers were rejected (e.g. invalid ids): don't
            # pretend success with an empty 200 that clients can't interpret
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "Invalid marker"})
          else
            RestAdapter.json(conn, result)
          end
      end
    end

    defp marker_params_present?(params) do
      Enum.any?(
        maybe_apply(Markers, :valid_timelines, [], fallback_return: []),
        &match?(%{"last_read_id" => _}, params[&1])
      )
    end

    defp requested_timelines(params) do
      valid = maybe_apply(Markers, :valid_timelines, [], fallback_return: [])

      case params["timeline[]"] || params["timeline"] do
        nil ->
          valid

        list when is_list(list) ->
          Enum.filter(list, &(&1 in valid))

        single when is_binary(single) ->
          if single in valid, do: [single], else: []
      end
    end
  end
end
