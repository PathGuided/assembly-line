defmodule FactoryHarnessUiWeb.ThreadLive.RunnerImagesComponent do
  @moduledoc false
  use FactoryHarnessUiWeb, :live_component

  alias FactoryHarnessUi.RunnerImages

  @impl true
  def mount(socket) do
    {:ok, assign(socket, user_id: nil, org_id: nil, images: [], state: :idle, error: nil)}
  end

  @impl true
  def update(assigns, socket) do
    organizations =
      Enum.filter(assigns.account["orgs"] || [], &(&1["runner_images_enabled"] == true))

    %{org_id: org_id, user_id: previous_user_id} = socket.assigns
    user_id = get_in(assigns.account, ["user", "id"])

    socket =
      if user_id == previous_user_id and Enum.any?(organizations, &(&1["id"] == org_id)) do
        socket
      else
        assign(socket,
          org_id: get_in(List.first(organizations) || %{}, ["id"]),
          images: [],
          state: :idle,
          error: nil
        )
      end

    checkouts =
      for workspace <- assigns.workspaces, path <- workspace.repo_paths do
        %{path: path, label: "#{workspace.name} · #{path}"}
      end

    {:ok,
     assign(socket,
       id: assigns.id,
       user_id: user_id,
       organizations: organizations,
       checkouts: Enum.uniq_by(checkouts, & &1.path)
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section id={@id} class="space-y-5 text-[14px]" aria-labelledby="runner-images-heading">
      <h3 id="runner-images-heading" class="sr-only">Runner images</h3>
      <form id="runner-images-org-form" phx-change="select_org" phx-target={@myself}>
        <label for="runner-image-org" class="block text-[13px] font-semibold text-ink">
          Organization
        </label>
        <select
          id="runner-image-org"
          name="org_id"
          disabled={@state in [:building, :loading]}
          class="mt-1.5 h-10 w-full rounded-control border border-hairline-med bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-9 md:text-[13px]"
        >
          <option :for={org <- @organizations} value={org["id"]} selected={org["id"] == @org_id}>
            {org["name"]}
          </option>
        </select>
      </form>
      <form
        :if={@checkouts != []}
        id="runner-images-publish-form"
        phx-submit="publish_image"
        phx-target={@myself}
        class="space-y-3.5 border-t border-hairline pt-5"
      >
        <div>
          <label for="runner-image-checkout" class="block text-[13px] font-semibold text-ink">
            Local checkout
          </label>
          <select
            id="runner-image-checkout"
            name="checkout"
            required
            disabled={@state in [:building, :loading]}
            class="mt-1.5 h-10 w-full rounded-control border border-hairline-med bg-white px-3 text-[13.5px] text-ink focus:border-pine focus:outline-none focus:ring-2 focus:ring-pine/15 md:h-9 md:text-[13px]"
          >
            <option value="">Select a checkout</option>
            <option :for={entry <- @checkouts} value={entry.path}>{entry.label}</option>
          </select>
        </div>
        <p class="text-[13px] leading-[1.5] text-muted">
          Podman builds the checkout’s Containerfile or Dockerfile.
        </p>
        <div class="flex flex-wrap items-center gap-2.5">
          <button
            type="submit"
            disabled={@state in [:building, :loading]}
            class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control bg-cta px-4 text-[13px] font-semibold text-white transition-colors hover:bg-cta-hover disabled:opacity-60 md:min-h-0 md:h-8 md:px-3.5 md:text-[12.5px]"
          >
            {if @state == :building, do: "Building & uploading…", else: "Build and upload"}
          </button>
          <button
            type="button"
            phx-click="refresh_images"
            phx-target={@myself}
            disabled={@state in [:building, :loading]}
            class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink transition-colors hover:border-border-strong hover:bg-surface disabled:opacity-60 md:min-h-0 md:h-8 md:px-3 md:text-[12.5px]"
          >
            {if @state == :loading, do: "Refreshing…", else: "Refresh images"}
          </button>
        </div>
      </form>
      <p :if={@checkouts == []} class="text-[13.5px] leading-[1.5] text-muted">
        Add a local checkout to a workspace to build an image.
      </p>
      <button
        :if={@checkouts == []}
        type="button"
        phx-click="refresh_images"
        phx-target={@myself}
        disabled={@state == :loading}
        class="inline-flex min-h-[40px] cursor-pointer items-center rounded-control border border-hairline-med bg-white px-3.5 text-[13px] font-semibold text-ink transition-colors hover:border-border-strong hover:bg-surface disabled:opacity-60 md:min-h-0 md:h-8 md:px-3 md:text-[12.5px]"
      >
        Refresh images
      </button>
      <p
        :if={@state == :building}
        class="border-l-[3px] border-l-pine bg-pine-bg/45 px-3.5 py-2 text-[13px] font-medium text-pine-fg"
        role="status"
      >
        Building and uploading image…
      </p>
      <p
        :if={@state == :loading}
        class="border-l-[3px] border-l-pine bg-canvas px-3.5 py-2 text-[13px] font-medium text-ink-2"
        role="status"
      >
        Loading images…
      </p>
      <p
        :if={@error}
        class="border-l-[3px] border-l-error bg-error-bg/75 px-3.5 py-2.5 text-[13px] font-medium text-error-fg"
        role="alert"
      >
        {@error}
      </p>
      <p :if={@state == :loaded and @images == []} class="text-[13px] text-muted">
        No uploaded images.
      </p>
      <div :if={@images != []} class="divide-y divide-hairline border-t border-hairline">
        <div
          :for={image <- @images}
          class="flex flex-wrap items-center justify-between gap-2 py-3 text-[13.5px]"
        >
          <span class="min-w-0 break-words font-semibold text-ink">{image["name"]}</span>
          <span class="shrink-0 rounded-badge bg-pine-bg px-2 py-0.5 text-[11px] font-semibold text-pine-fg">
            {state_label(image)}
          </span>
          <code :if={image["image_ref"]} class="basis-full break-all font-mono text-[12px] text-muted">
            {image["image_ref"]}
          </code>
        </div>
      </div>
    </section>
    """
  end

  @impl true
  def handle_event("select_org", %{"org_id" => id}, socket) do
    if socket.assigns.state != :building and
         Enum.any?(socket.assigns.organizations, &(&1["id"] == id)),
       do: {:noreply, socket |> assign(org_id: id, images: []) |> load_images()},
       else: {:noreply, socket}
  end

  def handle_event("refresh_images", _, socket) do
    if socket.assigns.state in [:building, :loading],
      do: {:noreply, socket},
      else: {:noreply, load_images(socket)}
  end

  def handle_event("publish_image", %{"checkout" => path}, socket) do
    %{user_id: user_id, org_id: id, checkouts: checkouts, state: state} = socket.assigns

    if is_binary(id) and state not in [:building, :loading] and
         Enum.any?(checkouts, &(&1.path == path)) do
      {:noreply,
       socket
       |> assign(state: :building, error: nil)
       |> start_async({:publish_image, user_id, id}, fn ->
         RunnerImages.publish(id, path, user_id: user_id)
       end)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_async(
        {:list_images, user_id, id},
        result,
        %{assigns: %{user_id: user_id, org_id: id}} = socket
      ) do
    case result do
      {:ok, {:ok, images}} ->
        {:noreply, assign(socket, images: images, state: :loaded)}

      _ ->
        {:noreply,
         assign(socket, state: :idle, error: "Could not load images for this organization.")}
    end
  end

  def handle_async(
        {:publish_image, user_id, id},
        result,
        %{assigns: %{user_id: user_id, org_id: id}} = socket
      ) do
    case result do
      {:ok, {:ok, image}} ->
        images = [image | Enum.reject(socket.assigns.images, &(&1["id"] == image["id"]))]
        {:noreply, assign(socket, state: :loaded, images: images)}

      {:ok, {:error, reason}} ->
        {:noreply, assign(socket, state: :idle, error: error_label(reason))}

      _ ->
        {:noreply, assign(socket, state: :idle, error: "Could not publish the image.")}
    end
  end

  def handle_async(_, _, socket), do: {:noreply, socket}

  defp load_images(%{assigns: %{user_id: user_id, org_id: id}} = socket) when is_binary(id),
    do:
      socket
      |> assign(state: :loading, error: nil)
      |> start_async({:list_images, user_id, id}, fn -> RunnerImages.list(id) end)

  defp load_images(socket), do: socket

  defp error_label(:podman_missing), do: "Install Podman and start its machine, then try again."

  defp error_label(:containerfile_missing),
    do: "Add a Containerfile or Dockerfile to the checkout."

  defp error_label(:build_failed),
    do: "Podman could not build the image. Check the Containerfile and Podman machine."

  defp error_label(:build_timeout), do: "The Podman build timed out."
  defp error_label({:http, 413}), do: "The built image exceeds the upload size limit."

  defp error_label({:http, 429}),
    do: "This organization has pending uploads. Wait for one to finish."

  defp error_label(_),
    do: "Could not publish the image. Check your connection and organization access."

  defp state_label(%{"state" => "ready"}), do: "Registered"
  defp state_label(%{"state" => "queued"}), do: "Queued for registration"
  defp state_label(%{"state" => "importing"}), do: "Registering"

  defp state_label(%{"state" => "failed", "error" => "invalid_archive"}),
    do: "Image archive is invalid"

  defp state_label(%{"state" => "failed", "error" => "invalid_platform"}),
    do: "Requires Linux AMD64"

  defp state_label(%{"state" => "failed"}), do: "Registration failed"
  defp state_label(%{"state" => "expired"}), do: "Upload expired"
  defp state_label(_), do: "Awaiting upload"
end
