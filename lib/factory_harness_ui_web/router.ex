defmodule FactoryHarnessUiWeb.Router do
  use FactoryHarnessUiWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :establish_browser_profile
    plug :fetch_live_flash
    plug :put_root_layout, html: {FactoryHarnessUiWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :profile_images do
    plug :fetch_session
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", FactoryHarnessUiWeb do
    pipe_through :api
    post "/internal/embeddings", InternalEmbeddingController, :create, log: false
    get "/internal/inference/v1/models/*path", InternalInferenceController, :models, log: false

    post "/internal/inference/v1/chat/completions",
         InternalInferenceController,
         :chat_completions, log: false

    get "/internal/tools/v1/tools", InternalToolsController, :index, log: false
    post "/internal/tools/v1/tools/:slug/invoke", InternalToolsController, :invoke, log: false

    get "/api/v1/workspaces/:workspace_id/*path", LocalSearchController, :proxy, log: false
    post "/api/v1/workspaces/:workspace_id/*path", LocalSearchController, :proxy, log: false
  end

  defp establish_browser_profile(conn, _opts) do
    FactoryHarnessUiWeb.BrowserProfile.establish(conn)
  end

  pipeline :design_assets do
    plug :put_secure_browser_headers
  end

  scope "/", FactoryHarnessUiWeb do
    pipe_through :design_assets

    get "/workspaces/:workspace_id/design-systems/:slug/assets/*path",
        DesignAssetController,
        :system

    get "/workspaces/:workspace_id/design-revisions/:id/preview", DesignAssetController, :revision
    get "/workspaces/:workspace_id/design-variants/:id/preview", DesignAssetController, :variant

    get "/workspaces/:workspace_id/design-components/:slug/preview",
        DesignAssetController,
        :component

    get "/workspaces/:workspace_id/design-fonts/:filename", DesignAssetController, :font

    get "/workspaces/:workspace_id/product-graph/assets/*path",
        DesignAssetController,
        :product_graph

    get "/workspaces/:workspace_id/product-graph/surfaces/:selector/capture",
        DesignAssetController,
        :surface_capture

    get "/workspaces/:workspace_id/threads/:thread_id/design-assets/*path",
        DesignAssetController,
        :show

    get "/workspaces/:workspace_id/qa-runs/:run_id/captures/*path",
        DesignAssetController,
        :qa_capture

    get "/verifications/:id/artifacts/*path",
        VerificationArtifactController,
        :show

    get "/workspaces/:workspace_id/research/:slug/sources/*path",
        ResearchAssetController,
        :show

    get "/custom-emojis/:id", CustomEmojiController, :show, log: false
  end

  scope "/", FactoryHarnessUiWeb do
    pipe_through :profile_images
    get "/profile-images/:version", ProfileImageController, :show
  end

  scope "/", FactoryHarnessUiWeb do
    pipe_through :browser

    post "/auth/pathguided", CloudAuthController, :start, log: false
    get "/auth/callback", CloudAuthController, :callback, log: false
    get "/shared-attachments/:id", SharedAttachmentController, :show, log: false
    get "/chat-attachments/:id", ChatAttachmentController, :show, log: false

    live_session :default, on_mount: [FactoryHarnessUiWeb.ProviderUsageHook] do
      live "/", ThreadLive, :index
      live "/accounts", ThreadLive, :accounts
      live "/models", ThreadLive, :models
      live "/workspaces/:workspace_id", ThreadLive, :workspace
      live "/workspaces/:workspace_id/general", ThreadLive, :general
      live "/workspaces/:workspace_id/repositories", ThreadLive, :repositories
      live "/workspaces/:workspace_id/environment", ThreadLive, :environment
      live "/workspaces/:workspace_id/design-systems", DesignSystemsLive, :index
      live "/workspaces/:workspace_id/design-systems/:slug", DesignSystemsLive, :show
      live "/workspaces/:workspace_id/journeys", JourneysLive, :index
      live "/workspaces/:workspace_id/journeys/:journey_id", JourneysLive, :show
      live "/workspaces/:workspace_id/research", ResearchLive, :index
      live "/workspaces/:workspace_id/research/:slug", ResearchLive, :show
      live "/workspaces/:workspace_id/skills", SkillsLive, :index
      live "/workspaces/:workspace_id/skills/:scope/:slug", SkillsLive, :show
      live "/workspaces/:workspace_id/tools", ToolsLive, :index
      live "/workspaces/:workspace_id/tools/:slug", ToolsLive, :show
      live "/workspaces/:workspace_id/frozen-data", FrozenDataLive, :index
      live "/workspaces/:workspace_id/frozen-data/:dataset_id", FrozenDataLive, :show
      live "/workspaces/:workspace_id/qa", QaLive, :index
      live "/workspaces/:workspace_id/qa/runs/:run_id", QaLive, :show
      live "/workspaces/:workspace_id/epics", ThreadLive, :epics
      live "/workspaces/:workspace_id/epics/:epic_slug", ThreadLive, :epic
      live "/workspaces/:workspace_id/threads/:thread_id", ThreadLive, :thread
    end
  end
end
