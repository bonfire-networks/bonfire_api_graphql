# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.API.GraphQL.CommonResolver do
  alias Needle.ULID
  alias Bonfire.API.GraphQL

  alias Bonfire.API.GraphQL

  alias Bonfire.API.GraphQL.Fields
  # Pages,
  # FetchFields,
  # FetchPage,
  alias Bonfire.API.GraphQL.ResolveFields
  alias Bonfire.API.GraphQL.ResolvePages

  alias Bonfire.Common.Needles

  # alias CommonsPub.Common

  # def resolve_context_type(%CommonsPub.Communities.Community{}, _), do: :community
  # def resolve_context_type(%CommonsPub.Collections.Collection{}, _), do: :collection
  # def resolve_context_type(%Organisation{}, _), do: :organisation
  # def resolve_context_type(%{}, _), do: :community

  def created_at_edge(%{id: id}, _, _), do: ULID.timestamp(id)

  def context_edge(%{context_id: id}, _, info) do
    ResolveFields.run(%ResolveFields{
      module: __MODULE__,
      fetcher: :fetch_context_edge,
      context: id,
      info: info
    })
  end

  def context_edge(_, _, _info) do
    {:ok, nil}
  end

  def fetch_context_edge(info, ids) do
    # {:ok, ptrs} = Needles.many(id: List.flatten(ids))
    Fields.new(
      Needles.list!(ids, current_user: GraphQL.current_user(info)),
      &Map.get(&1, :id)
    )
  end

  def context_edges(%{context_ids: ids}, %{} = page_opts, info) do
    ResolvePages.run(%ResolvePages{
      module: __MODULE__,
      fetcher: :fetch_context_edges,
      context: ids,
      page_opts: page_opts,
      info: info
    })
  end

  def fetch_context_edges(_page_opts, info, pointers) do
    # `shared_user` tells an organisation from a person; `prune: true` batches it per schema and skips the schemas without it
    {:ok,
     pointers
     |> Needles.list!(current_user: GraphQL.current_user(info))
     |> Bonfire.Common.Config.repo().maybe_preload(:shared_user, prune: true)}
  end

  # def loaded_context(%Community{}=community), do: repo().preload(community, :character)
  # def loaded_context(%Collection{}=collection), do: repo().preload(collection, :character)
  # def loaded_context(%User{}=user), do: repo().preload(user, :character)
  # def loaded_context(other), do: other

  @doc "Returns the canonical url for a thing or character"
  def canonical_url_edge(obj, _, _),
    do: {:ok, Bonfire.Common.URIs.canonical_url(obj)}

  @doc "Returns the username for a character"
  def display_username_edge(object, _, _) do
    {:ok,
     Bonfire.Common.Utils.maybe_apply(
       Bonfire.Me.Characters,
       :display_username,
       object
     )}
  end

  def is_public_edge(parent, _, _), do: {:ok, not is_nil(parent.published_at)}
  def is_local_edge(%{is_local: is_local}, _, _), do: {:ok, is_local}
  def is_disabled_edge(parent, _, _), do: {:ok, not is_nil(parent.disabled_at)}
  def is_hidden_edge(parent, _, _), do: {:ok, not is_nil(parent.hidden_at)}
  def is_deleted_edge(parent, _, _), do: {:ok, not is_nil(parent.deleted_at)}

  def scope_edge(%{in_scope_of: ids}, page_opts, info),
    do: context_edges(%{context_ids: ids}, page_opts, info)

  def scope_edge(%{context_id: id}, page_opts, info),
    do: scope_edge(%{in_scope_of: [id]}, page_opts, info)

  def scope_edge(_, _, _), do: {:ok, nil}

  def current_location_edge(%{current_location_id: id} = thing, _, _) when not is_nil(id) do
    thing = Bonfire.Common.Config.repo().preload(thing, :current_location)

    if module = Bonfire.Common.Extend.maybe_module(Bonfire.Geolocate.Geolocations) do
      {:ok, module.populate_coordinates(Map.get(thing, :current_location, nil))}
    else
      {:ok, Map.get(thing, :current_location)}
    end
  end

  def current_location_edge(_, _, _), do: {:ok, nil}

  # TODO: no SDL field uses this while `atLocation` is out of the ValueFlows SDL
  # def at_location_edge(%{at_location_id: id} = thing, _, _) when not is_nil(id) do
  #   thing = Bonfire.Common.Config.repo().preload(thing, :at_location)
  #
  #   if module = Bonfire.Common.Extend.maybe_module(Bonfire.Geolocate.Geolocations) do
  #     {:ok, module.populate_coordinates(Map.get(thing, :at_location, nil))}
  #   else
  #     {:ok, Map.get(thing, :at_location)}
  #   end
  # end
  #
  # def at_location_edge(_, _, _), do: {:ok, nil}

  def tags_edges(a, b, c) do
    if module = Bonfire.Common.Extend.maybe_module(Bonfire.Tag.GraphQL.TagResolver) do
      module.tags_edges(a, b, c)
    else
      {:ok, nil}
    end
  end

  def maybe_upload(user, changes, info) do
    if module = Bonfire.Common.Extend.maybe_module(Bonfire.Files.GraphQL) do
      module.upload(user, changes, info)
    else
      {:ok, %{}}
    end
  end

  def delete(%{context_id: id}, info) do
    if objects = Bonfire.Common.Extend.maybe_module(Bonfire.Social.Objects) do
      with {:ok, user} <- GraphQL.current_user_or_not_logged_in(info),
           {:ok, deleted} <- objects.delete(id, current_user: user) do
        {:ok, deleted}
      else
        _e ->
          GraphQL.not_permitted("to delete this")
      end
    else
      {:error, "Generic deletion is not supported."}
    end
  end
end
