defmodule Bonfire.API.GraphQL.MastoCompatible.Router do
  @behaviour Bonfire.UI.Common.RoutesModule
  # @api_spec Path.join(:code.priv_dir(:bonfire_api_graphql), "specs/akkoma-openapi.json")

  defmacro __using__(_) do
    quote do
      # Define a pipeline for API routes with Oaskit/JSV validation
      pipeline :masto_api do
        # Mastodon apps send no Accept header, and `:basic_json` then picks `activity+json`, its first format, for which `render_errors` has no view, so errors answered an HTML page; negotiating `json` first gives them the Mastodon `{"error": ...}` body
        plug :accepts, ["json", "activity+json", "ld+json"]

        # plug Oaskit.Plugs.SpecProvider, spec: Bonfire.API.MastoCompatible.Schema
        plug :rate_limit,
          key_prefix: :api,
          scale_ms: 60_000,
          limit: 60

        # in tests, check each response against the Mastodon spec (when MASTO_VALIDATE is set)
        if Application.compile_env(:bonfire, :env) == :test do
          plug Bonfire.API.MastoCompat.Test.ValidateResponse
        end
      end

      # Refuses write requests (non-GET) made with a token that lacks the Mastodon scope the endpoint needs; use after :load_authorization
      pipeline :require_masto_scope do
        plug Bonfire.API.GraphQL.Plugs.RequireMastoScope
      end

      # Pipeline for authenticated routes that require email confirmation (Mastodon-compatible)
      pipeline :require_confirmed do
        plug Bonfire.API.GraphQL.Plugs.RequireConfirmed
      end

      # if Bonfire.Common.Extend.module_enabled?(Bonfire.OpenID.Plugs.Authorize) do

      # Mastodon-compatible API routes
      # import Bonfire.OpenID.Plugs.Authorize

      # Health check endpoints (Kubernetes-style probes)
      scope "/" do
        get "/livez", Bonfire.API.MastoCompatible.HealthController, :livez
        get "/readyz", Bonfire.API.MastoCompatible.HealthController, :readyz
      end

      # Public routes (no auth required)
      scope "/api/v1" do
        pipe_through([:basic_json, :masto_api, :throttle_forms])

        # App registration - used by clients to get client_id/secret before any user auth
        post "/apps", Bonfire.API.MastoCompatible.AppController, :create
      end

      # Trends - public endpoints (no auth required)
      scope "/api/v1" do
        pipe_through([:basic_json, :masto_api])

        get "/trends/links", Bonfire.Social.Web.MastoTrendsController, :links
        get "/trends/statuses", Bonfire.Social.Web.MastoTrendsController, :statuses
        get "/trends/tags", Bonfire.Social.Web.MastoTrendsController, :tags
        # Deprecated alias of /trends/tags; Mastodon iOS asks it first
        get "/trends", Bonfire.Social.Web.MastoTrendsController, :tags
      end

      # Public reads: no token needed, a signed-in reader is still loaded; Mastodon serves these to guests (masto-live-fixes step 1, decisions 1, 2). Before the authenticated scope below, whose `/timelines/:feed` would otherwise catch `/timelines/public`
      scope "/api/v1" do
        pipe_through([:basic_json, :masto_api, :load_authorization])

        get "/instance", Bonfire.API.MastoCompatible.InstanceController, :show
        get "/instance/peers", Bonfire.API.MastoCompatible.InstanceController, :peers

        get "/instance/translation_languages",
            Bonfire.API.MastoCompatible.InstanceController,
            :translation_languages

        get "/instance/extended_description",
            Bonfire.API.MastoCompatible.InstanceController,
            :extended_description

        get "/custom_emojis", Bonfire.API.MastoCompatible.InstanceController, :custom_emojis
        get "/timelines/public", Bonfire.Social.Web.MastoTimelineController, :public
        get "/timelines/local", Bonfire.Social.Web.MastoTimelineController, :local
        get "/timelines/tag/:hashtag", Bonfire.Social.Web.MastoTimelineController, :hashtag
      end

      # Routes that don't require authentication but still check if user is logged in (signup etc)
      scope "/api/v1" do
        pipe_through([:basic_json, :masto_api, :throttle_forms, :load_authorization])

        # Verify app credentials - returns the Application entity for the token's OAuth app
        get "/apps/verify_credentials",
            Bonfire.API.MastoCompatible.AppController,
            :verify_credentials

        # Account registration - MUST work before email confirmation
        post "/accounts", Bonfire.Me.Web.MastoSignupController, :create

        # Account lookup by webfinger - allowed for unconfirmed accounts (to check username availability)
        get "/accounts/lookup",
            Bonfire.Me.Web.MastoAccountController,
            :lookup

        # Resend confirmation email
        post "/emails/confirmations", Bonfire.Me.Web.MastoSignupController, :resend_confirmation

        # Status GET endpoints (more specific routes before generic, doesn't require auth to view public statuses)
        get "/statuses/:id/context", Bonfire.Social.Web.MastoStatusController, :context

        get "/statuses/:id/favourited_by",
            Bonfire.Social.Web.MastoStatusController,
            :favourited_by

        get "/statuses/:id/reblogged_by",
            Bonfire.Social.Web.MastoStatusController,
            :reblogged_by

        get "/statuses/:id/source", Bonfire.Social.Web.MastoStatusController, :source

        get "/statuses/:id", Bonfire.Social.Web.MastoStatusController, :show

        get "/search", Bonfire.Search.Web.MastoSearchController, :search
      end

      # Routes that require authentication but work WITHOUT email confirmation
      scope "/api/v1" do
        pipe_through([
          :basic_json,
          :masto_api,
          :load_authorization,
          :require_authenticated_user,
          :require_masto_scope
        ])

        # Stubs for features Bonfire does not have yet: Phanpy and Elk call them at start (masto-live-fixes decision 11)
        get "/announcements", Bonfire.API.MastoCompatible.InstanceController, :announcements

        # Featured accounts, which Bonfire doesn't have; Mastodon iOS asks on every profile
        get "/endorsements", Bonfire.API.MastoCompatible.InstanceController, :endorsements

        get "/accounts/:id/endorsements",
            Bonfire.API.MastoCompatible.InstanceController,
            :endorsements

        # v1 suggestions: plain accounts, the shape Ice Cubes reads (masto-live-fixes step 3)
        get "/suggestions", Bonfire.Me.Web.MastoAccountController, :suggestions_v1

        # Markers - timeline position tracking (stub for client compatibility)
        get "/markers", Bonfire.API.MastoCompatible.MarkersController, :index
        post "/markers", Bonfire.API.MastoCompatible.MarkersController, :create

        # More specific routes must come BEFORE less specific ones
        get "/accounts/:id/statuses",
            Bonfire.Social.Web.MastoTimelineController,
            :user_statuses

        get "/accounts/:id/followers",
            Bonfire.Me.Web.MastoAccountController,
            :followers

        get "/accounts/:id/following",
            Bonfire.Me.Web.MastoAccountController,
            :following

        # Account featured tags - get pinned hashtags for any account
        get "/accounts/:id/featured_tags",
            Bonfire.Tag.Web.MastoTagController,
            :account_featured_tags

        # Account lists - get lists containing an account
        get "/accounts/:id/lists",
            Bonfire.Boundaries.Web.MastoListController,
            :account_lists

        # Account relationships - MUST come before /accounts/:id
        get "/accounts/relationships",
            Bonfire.Me.Web.MastoAccountController,
            :relationships

        # Account search - MUST come before /accounts/:id
        get "/accounts/search",
            Bonfire.Me.Web.MastoAccountController,
            :search

        # Themes - MUST come before /accounts/:id (not implemented, return empty array)
        get "/accounts/themes",
            Bonfire.API.MastoCompatible.InstanceController,
            :themes

        # Familiar followers - MUST come before /accounts/:id
        get "/accounts/familiar_followers",
            Bonfire.Me.Web.MastoAccountController,
            :familiar_followers

        # Verify credentials - MUST come before /accounts/:id
        # Confirmation check is handled in the adapter (returns 403 for unconfirmed)
        get "/accounts/verify_credentials",
            Bonfire.Me.Web.MastoAccountController,
            :verify_credentials

        get "/accounts/:id", Bonfire.Me.Web.MastoAccountController, :show

        # Several accounts by `id[]`
        get "/accounts", Bonfire.Me.Web.MastoAccountController, :index

        get "/preferences",
            Bonfire.Me.Web.MastoAccountController,
            :show_preferences

        # Notification requests (pending follow requests) - MUST come before /notifications/:id
        get "/notifications/requests",
            Bonfire.Social.Web.MastoTimelineController,
            :notification_requests

        # Before /notifications/:id, which would otherwise catch them (masto-live-fixes decision 4)
        get "/notifications/policy",
            Bonfire.Social.Web.MastoTimelineController,
            :notification_policy_v1

        get "/notifications/unread_count",
            Bonfire.Social.Web.MastoTimelineController,
            :notifications_unread_count

        post "/notifications/:id/dismiss",
             Bonfire.Social.Web.MastoTimelineController,
             :dismiss_notification

        get "/notifications/:id", Bonfire.Social.Web.MastoTimelineController, :notification
        get "/notifications", Bonfire.Social.Web.MastoTimelineController, :notifications

        # Bookmarks
        get "/bookmarks", Bonfire.Social.Web.MastoTimelineController, :bookmarks

        # Favourites
        get "/favourites", Bonfire.Social.Web.MastoTimelineController, :favourites

        # Mutes and Blocks lists
        get "/mutes", Bonfire.Me.Web.MastoAccountController, :mutes
        get "/blocks", Bonfire.Me.Web.MastoAccountController, :blocks

        get "/lists", Bonfire.Boundaries.Web.MastoListController, :index

        # Timelines - specific routes before generic (public, local and tag are in the public scope above)
        get "/timelines/home", Bonfire.Social.Web.MastoTimelineController, :home

        get "/timelines/:feed", Bonfire.Social.Web.MastoTimelineController, :timeline

        # Media endpoints
        get "/media/:id", Bonfire.Files.Web.MastoMediaController, :show

        # OAuth token managemen
        get "/tokens", Bonfire.OpenID.Web.MastoTokensController, :index
        post "/tokens/:id/invalidate", Bonfire.OpenID.Web.MastoTokensController, :invalidate
        get "/tokens/:id", Bonfire.OpenID.Web.MastoTokensController, :show
      end

      # Routes that REQUIRE email confirmation
      scope "/api/v1" do
        pipe_through([
          :basic_json,
          :masto_api,
          :load_authorization,
          :require_authenticated_user,
          :require_masto_scope,
          :require_confirmed
        ])

        # NOTE: add here to override wrong priority order of routes

        # Account update credentials - MUST come before /accounts/:id
        patch "/accounts/update_credentials",
              Bonfire.Me.Web.MastoAccountController,
              :update_credentials

        # Account deletion and migration
        post "/accounts/delete", Bonfire.Me.Web.MastoAccountController, :delete_account
        post "/accounts/alias", Bonfire.Me.Web.MastoAccountController, :alias_account
        post "/accounts/move", Bonfire.Me.Web.MastoAccountController, :move_account

        # Profile image deletion
        delete "/profile/avatar", Bonfire.Me.Web.MastoAccountController, :delete_avatar
        delete "/profile/header", Bonfire.Me.Web.MastoAccountController, :delete_header

        # Account actions - follow/unfollow/mute/unmute/block/unblock
        post "/accounts/:id/follow", Bonfire.Me.Web.MastoAccountController, :follow
        post "/accounts/:id/unfollow", Bonfire.Me.Web.MastoAccountController, :unfollow
        post "/accounts/:id/mute", Bonfire.Me.Web.MastoAccountController, :mute
        post "/accounts/:id/unmute", Bonfire.Me.Web.MastoAccountController, :unmute
        post "/accounts/:id/block", Bonfire.Me.Web.MastoAccountController, :block
        post "/accounts/:id/unblock", Bonfire.Me.Web.MastoAccountController, :unblock

        # Status creation - must come before /statuses/:id routes
        post "/statuses", Bonfire.Posts.Web.MastoStatusController, :create

        put "/statuses/:id", Bonfire.Social.Web.MastoStatusController, :update
        delete "/statuses/:id", Bonfire.Social.Web.MastoStatusController, :delete

        # Status POST interactions
        post "/statuses/:id/favourite", Bonfire.Social.Web.MastoStatusController, :favourite

        post "/statuses/:id/unfavourite",
             Bonfire.Social.Web.MastoStatusController,
             :unfavourite

        post "/statuses/:id/reblog", Bonfire.Social.Web.MastoStatusController, :reblog
        post "/statuses/:id/unreblog", Bonfire.Social.Web.MastoStatusController, :unreblog
        post "/statuses/:id/bookmark", Bonfire.Social.Web.MastoStatusController, :bookmark
        post "/statuses/:id/unbookmark", Bonfire.Social.Web.MastoStatusController, :unbookmark
        post "/statuses/:id/pin", Bonfire.Social.Web.MastoStatusController, :pin
        post "/statuses/:id/unpin", Bonfire.Social.Web.MastoStatusController, :unpin

        # Notifications
        post "/notifications/clear",
             Bonfire.Social.Web.MastoTimelineController,
             :clear_notifications

        # Follow Requests - specific routes before generic
        get "/follow_requests/outgoing",
            Bonfire.Me.Web.MastoAccountController,
            :follow_requests_outgoing

        post "/follow_requests/:account_id/authorize",
             Bonfire.Me.Web.MastoAccountController,
             :authorize_follow_request

        post "/follow_requests/:account_id/reject",
             Bonfire.Me.Web.MastoAccountController,
             :reject_follow_request

        get "/follow_requests",
            Bonfire.Me.Web.MastoAccountController,
            :follow_requests

        # Conversations (DM threads) - specific routes before generic
        post "/conversations/:id/read",
             Bonfire.Messages.Web.MastoConversationController,
             :mark_read

        delete "/conversations/:id", Bonfire.Messages.Web.MastoConversationController, :delete
        get "/conversations", Bonfire.Messages.Web.MastoConversationController, :index

        # Lists - specific routes before generic
        get "/lists/:id/accounts", Bonfire.Boundaries.Web.MastoListController, :accounts
        post "/lists/:id/accounts", Bonfire.Boundaries.Web.MastoListController, :add_accounts

        delete "/lists/:id/accounts",
               Bonfire.Boundaries.Web.MastoListController,
               :remove_accounts

        get "/lists/:id", Bonfire.Boundaries.Web.MastoListController, :show
        put "/lists/:id", Bonfire.Boundaries.Web.MastoListController, :update
        delete "/lists/:id", Bonfire.Boundaries.Web.MastoListController, :delete
        post "/lists", Bonfire.Boundaries.Web.MastoListController, :create

        # Tags - follow/unfollow hashtags (specific routes before generic)
        post "/tags/:name/follow", Bonfire.Tag.Web.MastoTagController, :follow
        post "/tags/:name/unfollow", Bonfire.Tag.Web.MastoTagController, :unfollow
        get "/tags/:name", Bonfire.Tag.Web.MastoTagController, :show
        get "/followed_tags", Bonfire.Tag.Web.MastoTagController, :followed

        # Featured tags - pinned hashtags on user profile
        get "/featured_tags", Bonfire.Tag.Web.MastoTagController, :featured
        post "/featured_tags", Bonfire.Tag.Web.MastoTagController, :feature
        delete "/featured_tags/:id", Bonfire.Tag.Web.MastoTagController, :unfeature

        # Polls - view and vote (specific routes before generic)
        post "/polls/:id/votes", Bonfire.Poll.Web.MastoPollController, :vote
        get "/polls/:id", Bonfire.Poll.Web.MastoPollController, :show

        get "/timelines/list/:list_id",
            Bonfire.Social.Web.MastoTimelineController,
            :list_timeline

        # media
        put "/media/:id", Bonfire.Files.Web.MastoMediaController, :update
        post "/media", Bonfire.Files.Web.MastoMediaController, :create

        # TODO: move these routes to Notify?
        # Push subscription (web push notifications)
        post "/push/subscription", Bonfire.Notify.Web.MastoPushController, :create
        get "/push/subscription", Bonfire.Notify.Web.MastoPushController, :show
        put "/push/subscription", Bonfire.Notify.Web.MastoPushController, :update
        delete "/push/subscription", Bonfire.Notify.Web.MastoPushController, :delete

        # Reports - specific route before generic
        get "/reports/:id", Bonfire.Social.Web.MastoReportController, :show
        get "/reports", Bonfire.Social.Web.MastoReportController, :index
        post "/reports", Bonfire.Social.Web.MastoReportController, :create
      end

      # Streaming health check (public, no auth required)
      scope "/api/v1" do
        get "/streaming/health", Bonfire.Notify.Web.StreamingController, :health
      end

      # SSE streaming (no :browser or :basic_json pipeline — they restrict Accept headers)
      scope "/api/v1", Bonfire.Notify.Web do
        pipe_through([:load_current_auth, :load_authorization, :require_authenticated_user])

        get "/streaming", StreamingController, :stream
      end

      scope "/api/v1-bonfire", Bonfire.Notify.Web do
        pipe_through([:load_current_auth, :load_authorization, :require_authenticated_user])

        get "/streaming", StreamingController, :stream
      end

      # Public v2 routes (no auth required, but still load user if present)
      scope "/api/v2" do
        pipe_through([:basic_json, :masto_api, :load_authorization])

        get "/instance", Bonfire.API.MastoCompatible.InstanceController, :show_v2
        get "/search", Bonfire.Search.Web.MastoSearchController, :search
      end

      scope "/api/v2" do
        pipe_through([
          :basic_json,
          :masto_api,
          :load_authorization,
          :require_authenticated_user,
          :require_masto_scope
        ])

        # Suggestions - accounts to follow
        get "/suggestions", Bonfire.Me.Web.MastoAccountController, :suggestions

        # Stub: Bonfire has no filters yet (masto-live-fixes decision 11)
        get "/filters", Bonfire.API.MastoCompatible.InstanceController, :filters

        # Media upload (async - returns 202 Accepted)
        post "/media", Bonfire.Files.Web.MastoMediaController, :create_v2

        # Grouped notifications
        get "/notifications", Bonfire.Social.Web.MastoTimelineController, :grouped_notifications

        # Before /notifications/:group_key, which would otherwise catch them and answer 501 (live testing L4, masto-live-fixes decision 4)
        get "/notifications/policy",
            Bonfire.Social.Web.MastoTimelineController,
            :notification_policy

        get "/notifications/unread_count",
            Bonfire.Social.Web.MastoTimelineController,
            :notifications_unread_count

        get "/notifications/:group_key",
            Bonfire.Social.Web.MastoTimelineController,
            :grouped_notifications
      end

      scope "/api/v1-bonfire" do
        pipe_through([:basic_json, :masto_api, :load_authorization])

        get "/groups", Bonfire.Classify.Web.API.GroupsController, :index
        get "/groups/:id", Bonfire.Classify.Web.API.GroupsController, :show
      end

      scope "/api/v1-bonfire" do
        pipe_through([
          :basic_json,
          :masto_api,
          :load_authorization,
          :require_authenticated_user,
          :require_masto_scope
        ])

        post "/groups", Bonfire.Classify.Web.API.GroupsController, :create
        patch "/groups/:id", Bonfire.Classify.Web.API.GroupsController, :update
        post "/groups/:id/join", Bonfire.Classify.Web.API.GroupsController, :join
        post "/groups/:id/leave", Bonfire.Classify.Web.API.GroupsController, :leave
        get "/groups/:id/members", Bonfire.Classify.Web.API.GroupsController, :list_members
        post "/groups/:id/members", Bonfire.Classify.Web.API.GroupsController, :add_member

        delete "/groups/:id/members/:account_id",
               Bonfire.Classify.Web.API.GroupsController,
               :remove_member

        # moved to `bonfire_gatherings` (deprecated until the native events API)
        # get "/timelines/events", Bonfire.Social.Events.MastoEventsController, :events_timeline
        # get "/accounts/:id/events", Bonfire.Social.Events.MastoEventsController, :user_events
        # get "/events/:id", Bonfire.Social.Events.MastoEventsController, :show
        get "/timelines/events", Bonfire.Gatherings.API.MastoEventsController, :events_timeline
        get "/accounts/:id/events", Bonfire.Gatherings.API.MastoEventsController, :user_events
        get "/events/:id", Bonfire.Gatherings.API.MastoEventsController, :show

        get "/locations", Bonfire.Geolocate.Web.MastoLocationsController, :index
        get "/locations/:id", Bonfire.Geolocate.Web.MastoLocationsController, :show
        # add custom endpoints here
      end

      # scope "/" do
      # pipe_through([:basic_json, :load_authorization])
      # require Apical
      # Apical.router_from_file(unquote(@api_spec),
      #   controller: Bonfire.API.MastoCompatible,
      #   nest_all_json: false, # If enabled, nest all json request body payloads under the "_json" key. Otherwise objects payloads will be merged into `conn.params`.
      #   root: "/",
      #   dump: :all # temp: ony for debug
      # )
      # end

      # else
      #   IO.puts(
      #     "Mastodon-compatible API routes not included (Bonfire.OpenID not enabled, make sure the extension is included and you can ENABLE_SSO_PROVIDER=true in env)."
      #   )
      # end
    end
  end
end
