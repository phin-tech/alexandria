defmodule Alexandria.RateLimit do
  @moduledoc "In-memory request counters behind `AlexandriaWeb.Plugs.RateLimit`."

  use Hammer, backend: :ets
end
