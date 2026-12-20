defmodule AlexandriaWeb.CoreComponents do
  use Phoenix.Component

  attr :flash, :map, required: true

  def flash_group(assigns) do
    ~H"""
    <div class="flash-stack" aria-live="polite">
      <div :if={msg = Phoenix.Flash.get(@flash, :info)} class="flash flash-info" role="status">
        <%= msg %>
      </div>
      <div :if={msg = Phoenix.Flash.get(@flash, :error)} class="flash flash-error" role="alert">
        <%= msg %>
      </div>
    </div>
    """
  end

  attr :visibility, :string, required: true

  def visibility_badge(assigns) do
    ~H"""
    <span class={"badge badge-#{@visibility}"}>
      <%= if @visibility == "shared", do: "Shared", else: "Private" %>
    </span>
    """
  end

  attr :status, :string, default: "published"

  def status_badge(assigns) do
    ~H"""
    <span class="badge badge-status"><%= @status %></span>
    """
  end

  attr :role, :any, required: true

  def role_badge(assigns) do
    ~H"""
    <span :if={@role} class={"badge badge-role badge-role-#{@role}"}><%= @role %></span>
    """
  end

  def short_hash(nil), do: "—"
  def short_hash(hash) when is_binary(hash), do: String.slice(hash, 0, 12)

  def format_timestamp(nil), do: "—"

  def format_timestamp(%DateTime{} = dt) do
    Calendar.strftime(dt, "%b %-d, %Y · %H:%M UTC")
  end
end
