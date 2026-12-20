defmodule AlexandriaWeb.Presence do
  @moduledoc """
  Tracks live humans and AI agents collaborating on a document working draft.
  """

  use Phoenix.Presence,
    otp_app: :alexandria,
    pubsub_server: Alexandria.PubSub
end
