defmodule FactoryHarnessUi.Emojis.CustomEmoji do
  @moduledoc """
  Schema for workspace-scoped custom raster emojis (`:shortcode:`).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias FactoryHarnessUi.Workspaces.Workspace

  @allowed_content_types ~w(image/png image/jpeg image/gif image/webp)
  @max_bytes 512 * 1024
  @shortcode_regex ~r/\A[a-z0-9][a-z0-9_-]{0,31}\z/

  schema "custom_emojis" do
    field :shortcode, :string
    field :filename, :string
    field :content_type, :string
    field :byte_size, :integer
    field :storage_path, :string
    field :created_by, :string

    belongs_to :workspace, Workspace

    timestamps(type: :utc_datetime)
  end

  def max_bytes, do: @max_bytes
  def allowed_content_types, do: @allowed_content_types
  def shortcode_regex, do: @shortcode_regex

  def changeset(custom_emoji, attrs) do
    custom_emoji
    |> cast(attrs, [
      :workspace_id,
      :shortcode,
      :filename,
      :content_type,
      :byte_size,
      :storage_path,
      :created_by
    ])
    |> update_change(:shortcode, &normalize_shortcode/1)
    |> validate_required([
      :workspace_id,
      :shortcode,
      :filename,
      :content_type,
      :byte_size,
      :storage_path
    ])
    |> validate_format(:shortcode, @shortcode_regex,
      message:
        "must start with a letter or number and use only lowercase letters, numbers, _ or -"
    )
    |> validate_inclusion(:content_type, @allowed_content_types)
    |> validate_number(:byte_size, greater_than: 0, less_than_or_equal_to: @max_bytes)
    |> unique_constraint(:shortcode,
      name: :custom_emojis_workspace_id_shortcode_index,
      message: "is already taken in this workspace"
    )
  end

  defp normalize_shortcode(value) when is_binary(value) do
    value
    |> String.trim()
    |> String.trim_leading(":")
    |> String.trim_trailing(":")
    |> String.downcase()
  end

  defp normalize_shortcode(other), do: other
end
