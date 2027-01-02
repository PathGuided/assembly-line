defmodule FactoryHarnessUi.ProfileImages do
  @moduledoc """
  Current profile portrait storage: one 96x96 RGBA image per browser profile.

  Only the fixed pixel payload is accepted. No source file, filename or
  metadata is ever transferred or stored.
  """

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias FactoryHarnessUi.Repo

  @pubsub FactoryHarnessUi.PubSub
  @topic "profile_images"
  @id_regex ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
  @base64_regex ~r/\A[A-Za-z0-9+\/]{49152}\z/
  @pixels_size 36_864
  @png_size 96

  defmodule ProfileImage do
    @moduledoc false
    use Ecto.Schema
    import Ecto.Changeset

    @primary_key {:profile_id, :string, autogenerate: false}
    schema "profile_images" do
      field :version, :string
      field :pixels, :binary
    end

    def changeset(row, attrs) do
      row
      |> cast(attrs, [:profile_id, :version, :pixels])
      |> validate_required([:profile_id, :version, :pixels])
    end
  end

  def valid_id?(value) when is_binary(value), do: Regex.match?(@id_regex, value)
  def valid_id?(_value), do: false

  def generate_id, do: Ecto.UUID.generate()

  def subscribe do
    Phoenix.PubSub.subscribe(@pubsub, @topic)
    :ok
  rescue
    _ -> {:error, :unavailable}
  catch
    _, _ -> {:error, :unavailable}
  end

  @spec versions(term()) :: {:ok, %{optional(String.t()) => String.t()}} | {:error, :unavailable}
  def versions(ids) when is_list(ids) do
    valid_ids =
      ids
      |> Enum.filter(&valid_id?/1)
      |> Enum.uniq()

    if valid_ids == [] do
      {:ok, %{}}
    else
      rows =
        ProfileImage
        |> where([p], p.profile_id in ^valid_ids)
        |> select([p], [p.profile_id, p.version, p.pixels])
        |> Repo.all(log: false)

      if is_list(rows) do
        result =
          Enum.reduce(rows, %{}, fn row, acc ->
            [profile_id, version, pixels] = row_list(row)

            if valid_id?(profile_id) and valid_id?(version) and valid_pixels?(pixels) do
              Map.put(acc, profile_id, version)
            else
              acc
            end
          end)

        {:ok, result}
      else
        {:error, :unavailable}
      end
    end
  rescue
    _ -> {:error, :unavailable}
  catch
    _, _ -> {:error, :unavailable}
  end

  def versions(_ids), do: {:ok, %{}}

  @spec put(term(), term()) ::
          {:ok, String.t()} | {:error, :forbidden | :invalid_image | :unavailable}
  def put(profile_id, base64) do
    cond do
      not valid_id?(profile_id) ->
        {:error, :forbidden}

      true ->
        case decode_pixels(base64) do
          {:ok, pixels} -> put_pixels(profile_id, pixels)
          :error -> {:error, :invalid_image}
        end
    end
  end

  @spec remove(term()) :: {:ok, nil} | {:error, :forbidden | :unavailable}
  def remove(profile_id) do
    if valid_id?(profile_id) do
      result =
        Repo.transact(
          fn ->
            case Repo.get(ProfileImage, profile_id, log: false) do
              nil ->
                {:ok, {nil, :noop}}

              %ProfileImage{} = row ->
                case Repo.delete(row, log: false) do
                  {:ok, _} -> {:ok, {nil, :changed}}
                  {:error, _changeset} -> {:error, :unavailable}
                end
            end
          end,
          mode: :immediate
        )

      handle_write_result(result, profile_id)
    else
      {:error, :forbidden}
    end
  rescue
    _ -> {:error, :unavailable}
  catch
    _, _ -> {:error, :unavailable}
  end

  @spec fetch(term()) :: {:ok, binary()} | {:error, :not_found | :unavailable}
  def fetch(version) do
    if valid_id?(version) do
      row =
        ProfileImage
        |> where([p], p.version == ^version)
        |> Repo.one(log: false)

      cond do
        is_nil(row) ->
          {:error, :not_found}

        valid_id?(row.profile_id) and valid_id?(row.version) and valid_pixels?(row.pixels) ->
          case encode_png(row.pixels) do
            {:ok, png} -> {:ok, png}
            :error -> {:error, :unavailable}
          end

        true ->
          {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  rescue
    _ -> {:error, :unavailable}
  catch
    _, _ -> {:error, :unavailable}
  end

  defp put_pixels(profile_id, pixels) do
    result =
      Repo.transact(
        fn ->
          row = Repo.get(ProfileImage, profile_id, log: false)

          cond do
            not is_nil(row) and valid_id?(row.version) and valid_pixels?(row.pixels) and
                row.pixels == pixels ->
              {:ok, {row.version, :noop}}

            true ->
              version = generate_id()

              outcome =
                if is_nil(row) do
                  %ProfileImage{}
                  |> ProfileImage.changeset(%{
                    profile_id: profile_id,
                    version: version,
                    pixels: pixels
                  })
                  |> Repo.insert(log: false)
                else
                  row
                  |> ProfileImage.changeset(%{version: version, pixels: pixels})
                  |> Repo.update(log: false)
                end

              case outcome do
                {:ok, _saved} -> {:ok, {version, :changed}}
                {:error, _changeset} -> {:error, :unavailable}
              end
          end
        end,
        mode: :immediate
      )

    handle_write_result(result, profile_id)
  rescue
    _ -> {:error, :unavailable}
  catch
    _, _ -> {:error, :unavailable}
  end

  defp handle_write_result(result, profile_id) do
    case result do
      {:ok, {version, :noop}} ->
        {:ok, version}

      {:ok, {version, :changed}} ->
        broadcast_changed(profile_id)
        {:ok, version}

      _ ->
        {:error, :unavailable}
    end
  end

  defp broadcast_changed(profile_id) do
    _ = Phoenix.PubSub.broadcast(@pubsub, @topic, {:profile_image_changed, profile_id})
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp decode_pixels(base64) when is_binary(base64) do
    if byte_size(base64) == 49_152 and Regex.match?(@base64_regex, base64) do
      case Base.decode64(base64) do
        {:ok, pixels} when byte_size(pixels) == @pixels_size -> {:ok, pixels}
        _ -> :error
      end
    else
      :error
    end
  end

  defp decode_pixels(_base64), do: :error

  defp valid_pixels?(pixels), do: is_binary(pixels) and byte_size(pixels) == @pixels_size

  defp row_list(row) when is_list(row), do: row
  defp row_list(_row), do: [nil, nil, nil]

  # --- PNG encoding (96x96 RGBA, 8 bits/channel, straight alpha) ---

  defp encode_png(pixels) when is_binary(pixels) and byte_size(pixels) == @pixels_size do
    row_size = @png_size * 4

    raw =
      for row <- 0..(@png_size - 1), into: <<>> do
        <<0, binary_part(pixels, row * row_size, row_size)::binary>>
      end

    ihdr =
      <<@png_size::32, @png_size::32, 8, 6, 0, 0, 0>>

    png =
      <<137, 80, 78, 71, 13, 10, 26, 10>>
      |> chunk("IHDR", ihdr)
      |> chunk("IDAT", :zlib.compress(raw))
      |> chunk("IEND", <<>>)

    {:ok, png}
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  defp encode_png(_pixels), do: :error

  defp chunk(data, type, payload) do
    crc = :erlang.crc32(type <> payload)
    data <> <<byte_size(payload)::32, type::binary, payload::binary, crc::32>>
  end
end
