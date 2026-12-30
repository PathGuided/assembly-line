defmodule FactoryHarnessUi.Sync.Id do
  @moduledoc false

  def generate do
    milliseconds = System.system_time(:millisecond)
    <<random_a::12, random_b::62, _::6>> = :crypto.strong_rand_bytes(10)
    Ecto.UUID.load!(<<milliseconds::48, 7::4, random_a::12, 2::2, random_b::62>>)
  end
end
