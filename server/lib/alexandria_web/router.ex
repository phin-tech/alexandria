defmodule AlexandriaWeb.Router do
  use AlexandriaWeb, :router

  import AlexandriaWeb.Plugs.Auth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AlexandriaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_user
  end

  pipeline :api do
    plug :fetch_session
    plug :fetch_api_user
  end

  pipeline :api_auth do
    plug :require_auth
  end

  pipeline :api_auth_csrf do
    plug :require_auth
    plug :protect_session_from_forgery
  end

  pipeline :api_bearer_auth do
    plug :require_bearer_auth
  end

  # Streamable HTTP MCP endpoint powered by anubis_mcp
  scope "/mcp" do
    pipe_through :api

    forward "/", Anubis.Server.Transport.StreamableHTTP.Plug, server: Alexandria.MCPServer
  end

  # Public API v1 routes (reads work anonymously for shared docs; auth unlocks private docs)
  scope "/api/v1", AlexandriaWeb.API do
    pipe_through :api

    get "/health", HealthController, :index
    post "/auth/register", AuthController, :register
    post "/auth/tokens", AuthController, :create_token
    post "/validate", ValidateController, :create

    get "/documents", DocumentController, :index
    get "/documents/:id", DocumentController, :show
    get "/documents/:id/md", DocumentController, :markdown
    get "/documents/:id/versions", DocumentController, :list_versions
    get "/documents/:id/versions/:version", DocumentController, :show_version
    get "/documents/:id/versions/:version/md", DocumentController, :markdown
    get "/documents/:id/versions/:version/source", DocumentController, :source
    get "/documents/:id/versions/:version/rendered", DocumentController, :rendered
    get "/documents/:id/versions/:version/manifest", DocumentController, :manifest
    get "/documents/:id/versions/:version/ast", DocumentController, :ast
    get "/documents/:id/versions/:version/diff", DocumentController, :diff
    get "/documents/:id/versions/:version/docx", DocumentController, :docx
    get "/documents/:id/backlinks", DocumentController, :backlinks
    get "/documents/:id/versions/:version/diagrams/:node_id", DocumentController, :diagram
    get "/documents/:id/versions/:version/assets/*name", DocumentController, :asset
    get "/documents/:id/assets/:name", DocumentController, :doc_asset
    get "/documents/:id/annotations", AnnotationController, :index
    get "/glossary", GlossaryController, :index
  end

  # Authenticated API v1 reads (session cookie or bearer token)
  scope "/api/v1", AlexandriaWeb.API do
    pipe_through [:api, :api_auth]

    get "/documents/:id/collaborators", CollaboratorController, :index
  end

  # Authenticated API v1 endpoint supporting either bearer token OR browser session + CSRF
  scope "/api/v1", AlexandriaWeb.API do
    pipe_through [:api, :api_auth_csrf]

    post "/documents/:id/draft/publish_xml", DraftController, :publish_xml
    post "/documents/:id/uploads", DocumentController, :upload_asset
    post "/documents/:id/agent-suggest", DocumentController, :agent_suggest
  end

  # Authenticated API v1 mutations & token management
  scope "/api/v1", AlexandriaWeb.API do
    pipe_through [:api, :api_bearer_auth]

    get "/auth/tokens", AuthController, :list_tokens
    delete "/auth/tokens/:id", AuthController, :revoke_token
    post "/documents", DocumentController, :create
    patch "/documents/:id", DocumentController, :update
    delete "/documents/:id", DocumentController, :delete
    post "/documents/:id/versions", DocumentController, :create_version
    post "/documents/:id/versions/:version/restore", DocumentController, :restore_version
    post "/documents/:id/fork", DocumentController, :fork
    get "/documents/:id/share-links", DocumentController, :list_share_links
    post "/documents/:id/share-links", DocumentController, :create_share_link
    delete "/documents/:id/share-links/:link_id", DocumentController, :revoke_share_link
    post "/documents/:id/collaborators", CollaboratorController, :create
    delete "/documents/:id/collaborators/:user_id", CollaboratorController, :delete
    post "/documents/:id/annotations", AnnotationController, :create
    patch "/documents/:id/annotations/:annotation_id", AnnotationController, :update
    delete "/documents/:id/annotations/:annotation_id", AnnotationController, :delete
    post "/documents/:id/incorporate", AnnotationController, :incorporate
    post "/glossary", GlossaryController, :create
    patch "/glossary/:id", GlossaryController, :update
    delete "/glossary/:id", GlossaryController, :delete
  end

  # Public OIDC config endpoint
  scope "/api/v1", AlexandriaWeb do
    pipe_through :api

    get "/auth/oidc/config", OIDCController, :config
  end

  # OAuth 2.1 discovery, Dynamic Client Registration, and token exchange for MCP clients
  scope "/", AlexandriaWeb do
    pipe_through :api

    get "/.well-known/oauth-protected-resource", OAuthController, :protected_resource
    get "/.well-known/oauth-protected-resource/mcp", OAuthController, :protected_resource
    get "/.well-known/oauth-authorization-server", OAuthController, :authorization_server
    post "/oauth/register", OAuthController, :register
    post "/oauth/token", OAuthController, :token
  end

  # Raw Markdown artifact endpoints (works in browsers and curl without HTML Accept restriction)
  scope "/", AlexandriaWeb.API do
    pipe_through :api

    get "/documents/:id/md", DocumentController, :markdown
    get "/documents/:id/v/:version/md", DocumentController, :markdown
  end

  # Public share links, embeds, invites, slide mode, print/PDF & DOCX export
  scope "/", AlexandriaWeb do
    pipe_through :browser

    get "/s/:token", ShareController, :show_shared
    get "/s/:token/assets/*name", API.DocumentController, :shared_asset
    get "/embed/:id", ShareController, :embed
    get "/embed/s/:token", ShareController, :embed_shared
    get "/invites/:token", ShareController, :accept_invite
    get "/documents/:id/present", ShareController, :present
    get "/documents/:id/print", ShareController, :print_doc
    get "/documents/:id/export/docx", ShareController, :export_docx
  end

  # Browser session & OIDC routes
  scope "/", AlexandriaWeb do
    pipe_through :browser

    get "/oauth/authorize", OAuthController, :authorize
    post "/oauth/authorize", OAuthController, :authorize_decision
    get "/auth/oidc/login", OIDCController, :login
    get "/auth/oidc/callback", OIDCController, :callback
    get "/auth/oidc/:provider/login", OIDCController, :login
    get "/auth/oidc/:provider/callback", OIDCController, :callback
    post "/session", SessionController, :create
    post "/register", SessionController, :register
    delete "/session", SessionController, :delete

    live_session :authenticated, on_mount: [{AlexandriaWeb.AuthHooks, :require_authenticated_user}] do
      live "/glossary", GlossaryLive, :index
      live "/settings/tokens", TokensLive, :index
      live "/settings/ai", AiSettingsLive, :index
      live "/settings/mcp", McpGuideLive, :index
      live "/notifications", NotificationsLive, :index
      live "/documents/new", PublishLive, :new
    end

    live_session :admin, on_mount: [{AlexandriaWeb.AuthHooks, :require_admin}] do
      live "/admin/users", AdminUsersLive, :index
    end

    live_session :public, on_mount: [{AlexandriaWeb.AuthHooks, :mount_current_user}] do
      live "/", LibraryLive, :index
      live "/login", AuthLive, :login
      live "/register", AuthLive, :register
      live "/documents/:id", DocumentEditLive, :show
      live "/documents/:id/edit", DocumentEditLive, :edit
      live "/documents/:id/manage", DocumentManageLive, :manage
      live "/documents/:id/diff", DocumentDiffLive, :diff
      live "/documents/:id/v/:version", DocumentLive, :version
      live "/documents/:id/v/:version/manage", DocumentManageLive, :version_manage
    end
  end
end
