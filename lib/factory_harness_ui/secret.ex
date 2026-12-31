defmodule FactoryHarnessUi.Secret do
  @moduledoc """
  Opaque in-memory wrapper for sensitive credential values.

  The struct is constructed only through `new/1`, hides its value from `Inspect`,
  and refuses `Jason.Encoder` serialization so raw key material cannot accidentally
  leak into logs, telemetry, crash dumps, LiveView assigns, or JSON projections.
  Rejected input is never echoed in error tuples.
  """

  @max_bytes 65_536

  @enforce_keys [:value]
  defstruct [:value]

  @type t :: %__MODULE__{value: String.t()}

  @doc """
  Constructs a validated opaque secret from a binary.

  Rejects empty/blank strings, non-UTF-8 binaries, NUL bytes, embedded newlines,
  or values exceeding #{@max_bytes} bytes. Never echoes the rejected input.
  """
  @spec new(term()) :: {:ok, t()} | {:error, :invalid_secret}
  def new(value) when is_binary(value) do
    trimmed = String.trim(value)

    if trimmed != "" and
         String.valid?(trimmed) and
         byte_size(trimmed) <= @max_bytes and
         not String.contains?(trimmed, ["\n", "\r", <<0>>]) do
      {:ok, %__MODULE__{value: trimmed}}
    else
      {:error, :invalid_secret}
    end
  end

  def new(_), do: {:error, :invalid_secret}

  @doc "Unwraps the raw secret value strictly at the boundary where it is needed."
  @spec expose(t()) :: String.t()
  def expose(%__MODULE__{value: value}), do: value

  @doc "Returns a non-sensitive display mask (at most the last 4 graphemes when > 4 chars)."
  @spec mask(t() | String.t()) :: String.t()
  def mask(%__MODULE__{value: value}), do: mask(value)

  def mask(secret) when is_binary(secret) do
    trimmed = String.trim(secret)

    if String.length(trimmed) > 4 do
      "…" <> String.slice(trimmed, -4, 4)
    else
      "••••"
    end
  end

  @doc "Returns the lowercase hex SHA-256 digest of the secret."
  @spec sha256_hex(t() | String.t()) :: String.t()
  def sha256_hex(%__MODULE__{value: value}), do: sha256_hex(value)

  def sha256_hex(value) when is_binary(value) do
    :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)
  end

  @doc "Constant-time comparison between a secret and a candidate binary or secret."
  @spec secure_compare(t(), t() | String.t()) :: boolean()
  def secure_compare(%__MODULE__{value: a}, %__MODULE__{value: b}) do
    Plug.Crypto.secure_compare(a, b)
  end

  def secure_compare(%__MODULE__{value: a}, b) when is_binary(b) do
    Plug.Crypto.secure_compare(a, b)
  end

  def secure_compare(_, _), do: false
end

defimpl Inspect, for: FactoryHarnessUi.Secret do
  import Inspect.Algebra

  def inspect(_secret, _opts) do
    concat(["#FactoryHarnessUi.Secret<>"])
  end
end

defimpl Jason.Encoder, for: FactoryHarnessUi.Secret do
  def encode(_secret, _opts) do
    raise ArgumentError, "FactoryHarnessUi.Secret cannot be serialized to JSON"
  end
end
