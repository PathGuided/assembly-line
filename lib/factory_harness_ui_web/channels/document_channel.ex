defmodule FactoryHarnessUiWeb.DocumentChannel do
  @moduledoc false
  use Phoenix.Channel

  alias FactoryHarnessUi.CloudAuth
  alias FactoryHarnessUi.Sync.{Connection, DocBridge, Transport}

  @live_events ~w(doc:update doc:sync doc:request doc:awareness)
  @max_relay_bytes 250 * 1024

  @impl true
  def join(topic, %{"ticket" => ticket}, socket) do
    with {:ok, file, user} <- DocBridge.authorize(topic, ticket) do
      CloudAuth.subscribe()
      Connection.follow(file.cloud_topic)
      send(self(), :load_document)
      send(self(), :watch_disk)

      {:ok,
       %{name: user["name"], user_id: user["id"], writable: DocBridge.still_allowed?(file, true)},
       assign(socket, file: file, key: nil, disk_hash: nil)}
    else
      _ -> {:error, %{reason: "forbidden"}}
    end
  end

  @impl true
  def handle_info(:load_document, socket) do
    file = socket.assigns.file
    for bytes <- DocBridge.checkpoints(file), do: push(socket, "doc:checkpoint", {:binary, bytes})
    {content, hash} = DocBridge.read(file)
    push(socket, "doc:ready", %{markdown: content, disk_hash: hash})
    {:noreply, socket |> refresh_key() |> assign(:disk_hash, hash)}
  end

  def handle_info(:watch_disk, socket) do
    file = socket.assigns.file

    if DocBridge.still_allowed?(file) do
      {content, hash} = DocBridge.read(file)

      if is_binary(hash) and hash != socket.assigns.disk_hash and socket.assigns.disk_hash do
        push(socket, "doc:disk", %{markdown: content, disk_hash: hash})
      end

      Process.send_after(self(), :watch_disk, 1_000)
      {:noreply, if(is_binary(hash), do: assign(socket, :disk_hash, hash), else: socket)}
    else
      {:stop, :normal, socket}
    end
  end

  def handle_info({:pathguided_account, _}, socket) do
    if DocBridge.still_allowed?(socket.assigns.file),
      do: {:noreply, socket},
      else: {:stop, :normal, socket}
  end

  def handle_info({:shared_topic_frame, _, "joined", _}, socket) do
    push(socket, "doc:connected", %{})
    {:noreply, refresh_key(socket)}
  end

  def handle_info({:shared_topic_frame, _, "key:rotated", _}, socket),
    do: {:noreply, refresh_key(socket)}

  def handle_info({:shared_topic_frame, _, event, {:binary, cipher}}, socket)
      when event in @live_events do
    socket =
      case DocBridge.open_frame(socket.assigns.file, cipher, socket.assigns.key) do
        {:ok, bytes} ->
          push(socket, event, {:binary, bytes})
          socket

        _ ->
          next = refresh_key(socket)

          with {:ok, bytes} <- DocBridge.open_frame(next.assigns.file, cipher, next.assigns.key),
               do: push(next, event, {:binary, bytes})

          next
      end

    {:noreply, socket}
  end

  def handle_info({:shared_topic_frame, _, _, _}, socket), do: {:noreply, socket}

  @impl true
  def handle_in(event, {:binary, bytes}, socket)
      when event in @live_events and byte_size(bytes) <= @max_relay_bytes do
    file = socket.assigns.file
    write? = event in ["doc:update", "doc:sync"]

    if DocBridge.still_allowed?(file, write?) do
      broadcast_from!(socket, event, {:binary, bytes})
      socket = if socket.assigns.key, do: socket, else: refresh_key(socket)
      if socket.assigns.key, do: DocBridge.relay(file, event, bytes, socket.assigns.key)
      {:noreply, socket}
    else
      {:reply, {:error, %{reason: "forbidden"}}, socket}
    end
  end

  def handle_in("doc:checkpoint", {:binary, bytes}, socket)
      when byte_size(bytes) <= 1024 * 1024 do
    case DocBridge.store_checkpoint(socket.assigns.file, bytes) do
      :ok ->
        {:noreply, socket}

      _ ->
        {:reply, {:error, %{reason: "checkpoint_unavailable"}}, socket}
    end
  end

  def handle_in("doc:save", %{"markdown" => markdown, "disk_hash" => hash}, socket)
      when is_binary(markdown) and is_binary(hash) do
    case DocBridge.save(socket.assigns.file, markdown, hash) do
      {:ok, next_hash} ->
        {:reply, {:ok, %{disk_hash: next_hash}}, assign(socket, :disk_hash, next_hash)}

      {:error, :disk_changed, content, next_hash} ->
        {:reply, {:error, %{reason: "disk_changed", markdown: content, disk_hash: next_hash}},
         assign(socket, :disk_hash, next_hash)}

      {:error, :planner_active} ->
        {:reply, {:error, %{reason: "planner_active"}}, socket}

      _ ->
        {:reply, {:error, %{reason: "save_unavailable"}}, socket}
    end
  end

  def handle_in("doc:conflict", %{"markdown" => markdown}, socket) do
    case DocBridge.preserve_conflict(socket.assigns.file, markdown) do
      {:ok, filename} -> {:reply, {:ok, %{filename: filename}}, socket}
      _ -> {:reply, {:error, %{reason: "conflict_copy_unavailable"}}, socket}
    end
  end

  def handle_in(_, _, socket), do: {:reply, {:error, %{reason: "invalid_frame"}}, socket}

  defp refresh_key(socket) do
    case Transport.key(socket.assigns.file.workspace) do
      {:ok, key, epoch, _} -> assign(socket, :key, {key, epoch})
      _ -> assign(socket, :key, nil)
    end
  end
end
