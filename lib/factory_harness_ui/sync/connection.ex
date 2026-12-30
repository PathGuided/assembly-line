defmodule FactoryHarnessUi.Sync.Connection do
  @moduledoc "One authenticated Phoenix connection for the active desktop account."
  use Slipstream

  alias FactoryHarnessUi.{CloudAuth, Repo, Workspaces}
  alias FactoryHarnessUi.Sync.WorkspaceWorker

  def start_link(_), do: Slipstream.start_link(__MODULE__, nil, name: __MODULE__)

  def workspaces(workspaces), do: GenServer.cast(__MODULE__, {:workspaces, workspaces})

  def focus(workspace, thread, doc \\ nil),
    do: send_frame(workspace_topic(workspace), "presence:focus", %{thread: thread, document: doc})

  def typing(workspace, thread),
    do: send_frame(workspace_topic(workspace), "typing", %{thread: thread})

  def follow(topic, pid \\ self()), do: GenServer.cast(__MODULE__, {:follow, topic, pid})
  def unfollow(topic, pid \\ self()), do: GenServer.cast(__MODULE__, {:unfollow, topic, pid})
  def send_frame(topic, event, body), do: GenServer.cast(__MODULE__, {:push, topic, event, body})

  def command(topic, event, body),
    do: GenServer.call(__MODULE__, {:command, topic, event, body}, 6_000)

  def workspace_topic(id), do: "sync:workspace:#{id}"

  @impl Slipstream
  def init(_) do
    {:ok,
     new_socket()
     |> assign(:workspaces, %{})
     |> assign(:followers, %{})
     |> assign(:commands, %{})
     |> assign(:connect_timer, nil)
     |> assign(:failures, 0)
     |> assign(:expiry_timer, nil)}
  end

  @impl Slipstream
  def handle_cast({:workspaces, workspaces}, socket) do
    desired = Map.new(workspaces, &{workspace_topic(&1.cloud_workspace_id), &1.id})
    removed = Map.keys(socket.assigns.workspaces) -- Map.keys(desired)

    socket =
      Enum.reduce(removed, socket, fn topic, acc ->
        leave(acc, topic)
      end)
      |> assign(:workspaces, desired)

    socket =
      Enum.reduce(removed, socket, fn "sync:workspace:" <> id, socket ->
        Enum.reduce(socket.assigns.followers, socket, fn {topic, listeners}, socket ->
          if String.starts_with?(topic, ["sync:doc:#{id}:", "sync:run:#{id}:"]) do
            Enum.reduce(Map.keys(listeners), socket, &drop_follower(&2, topic, &1))
          else
            socket
          end
        end)
      end)

    socket =
      cond do
        desired == %{} ->
          if socket.assigns.connect_timer, do: Process.cancel_timer(socket.assigns.connect_timer)
          socket |> assign(:connect_timer, nil) |> disconnect()

        connected?(socket) ->
          join_desired(socket)

        socket.assigns.connect_timer ->
          socket

        true ->
          schedule_connect(socket, 0)
      end

    {:noreply, socket}
  end

  def handle_cast({:follow, topic, pid}, socket) do
    valid =
      Enum.any?(socket.assigns.workspaces, fn {"sync:workspace:" <> id, _} ->
        String.starts_with?(topic, ["sync:doc:#{id}:", "sync:run:#{id}:"])
      end)

    if valid and not Map.has_key?(Map.get(socket.assigns.followers, topic, %{}), pid) do
      ref = Process.monitor(pid)

      followers =
        Map.update(socket.assigns.followers, topic, %{pid => ref}, &Map.put(&1, pid, ref))

      {:noreply, socket |> assign(:followers, followers) |> join(topic)}
    else
      {:noreply, socket}
    end
  end

  def handle_cast({:unfollow, topic, pid}, socket),
    do: {:noreply, drop_follower(socket, topic, pid)}

  def handle_cast({:push, topic, event, body}, socket) do
    if connected?(socket), do: push(socket, topic, event, body)
    {:noreply, socket}
  end

  @impl Slipstream
  def handle_call({:command, topic, event, body}, from, socket) do
    case push(socket, topic, event, body, 4_000) do
      {:ok, reference} ->
        {:noreply, assign(socket, :commands, Map.put(socket.assigns.commands, reference, from))}

      {:error, _} ->
        {:reply, {:error, :offline}, socket}
    end
  end

  @impl Slipstream
  def handle_reply(reference, result, socket) do
    {from, commands} = Map.pop(socket.assigns.commands, reference)

    if from do
      response =
        case result do
          {:ok, _} -> :ok
          _ -> {:error, :team_control_unavailable}
        end

      GenServer.reply(from, response)
    end

    {:ok, assign(socket, :commands, commands)}
  end

  @impl Slipstream
  def handle_info(:connect_cloud, socket) do
    socket = assign(socket, :connect_timer, nil)

    cond do
      socket.assigns.workspaces == %{} ->
        {:noreply, socket}

      connected?(socket) ->
        {:noreply, socket}

      true ->
        case CloudAuth.access() do
          {:ok, access} ->
            token = "base64url.bearer.phx." <> Base.url_encode64(access.token, padding: false)
            uri = URI.parse(CloudAuth.base_url())

            uri = %{
              uri
              | scheme: if(uri.scheme == "https", do: "wss", else: "ws"),
                path: "/socket/app/websocket",
                query: "vsn=2.0.0"
            }

            opts = [
              uri: uri,
              headers: [{"sec-websocket-protocol", token}],
              mint_opts: [
                protocols: [:http1],
                transport_opts: [cacerts: :public_key.cacerts_get()]
              ]
            ]

            socket = connect!(socket, opts)
            ttl = max(1, access.expires_at - System.system_time(:second) - 20)

            {:noreply,
             assign(
               socket,
               :expiry_timer,
               Process.send_after(self(), :renew_cloud_socket, ttl * 1000)
             )}

          _ ->
            {:noreply, retry(socket)}
        end
    end
  end

  def handle_info(:renew_cloud_socket, socket), do: {:noreply, disconnect(socket)}

  def handle_info({:DOWN, _ref, :process, pid, _}, socket) do
    {:noreply,
     Enum.reduce(Map.keys(socket.assigns.followers), socket, &drop_follower(&2, &1, pid))}
  end

  @impl Slipstream
  def handle_connect(socket), do: {:ok, socket |> assign(:failures, 0) |> join_desired()}

  @impl Slipstream
  def handle_disconnect(_, socket) do
    if socket.assigns.expiry_timer, do: Process.cancel_timer(socket.assigns.expiry_timer)

    Enum.each(socket.assigns.commands, fn {_id, from} ->
      GenServer.reply(from, {:error, :offline})
    end)

    socket = assign(socket, expiry_timer: nil, commands: %{})
    {:ok, if(socket.assigns.workspaces == %{}, do: socket, else: retry(socket))}
  end

  @impl Slipstream
  def handle_join(topic, _, socket) do
    notify_followers(socket, topic, "joined", %{})
    if id = socket.assigns.workspaces[topic], do: WorkspaceWorker.wake(id)
    {:ok, socket}
  end

  @impl Slipstream
  def handle_message(topic, event, body, socket) do
    if id = socket.assigns.workspaces[topic] do
      case event do
        "segment:committed" -> WorkspaceWorker.wake(id)
        "policy:updated" -> update_policy(id, body)
        _ -> :ok
      end

      Workspaces.broadcast(id, {:shared_workspace_frame, id, event, body})
    else
      notify_followers(socket, topic, event, body)
    end

    {:ok, socket}
  end

  @impl Slipstream
  def handle_topic_close(topic, _, socket) do
    notify_followers(socket, topic, "closed", %{})
    {:ok, socket}
  end

  defp join_desired(socket) do
    Enum.reduce(
      Map.keys(socket.assigns.workspaces) ++ Map.keys(socket.assigns.followers),
      socket,
      &join(&2, &1)
    )
  end

  defp retry(socket) do
    failures = socket.assigns.failures
    delay = min(30_000, 500 * Integer.pow(2, min(6, failures))) + :rand.uniform(250)
    socket |> assign(:failures, failures + 1) |> schedule_connect(delay)
  end

  defp schedule_connect(socket, delay) do
    if socket.assigns.connect_timer, do: Process.cancel_timer(socket.assigns.connect_timer)
    assign(socket, :connect_timer, Process.send_after(self(), :connect_cloud, delay))
  end

  defp notify_followers(socket, topic, event, body) do
    for {pid, _} <- Map.get(socket.assigns.followers, topic, %{}),
        do: send(pid, {:shared_topic_frame, topic, event, body})
  end

  defp drop_follower(socket, topic, pid) do
    followers = socket.assigns.followers

    case Map.pop(Map.get(followers, topic, %{}), pid) do
      {nil, _} ->
        socket

      {ref, remaining} ->
        Process.demonitor(ref, [:flush])

        if map_size(remaining) == 0 do
          socket = assign(socket, :followers, Map.delete(followers, topic))
          leave(socket, topic)
        else
          assign(socket, :followers, Map.put(followers, topic, remaining))
        end
    end
  end

  defp update_policy(id, %{"policy" => policy, "role" => role}) do
    if workspace = Repo.get(Workspaces.Workspace, id) do
      if workspace.org_policy != policy or workspace.cloud_role != role do
        Repo.update!(Ecto.Changeset.change(workspace, org_policy: policy, cloud_role: role))
        Workspaces.broadcast(id, {:workspace_updated, id})
      end
    end
  end

  defp update_policy(_, _), do: :ok
end
