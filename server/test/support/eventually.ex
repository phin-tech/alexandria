defmodule Alexandria.Eventually do
  @moduledoc "Waits for something another process does, without guessing how long it takes."

  def wait_until(check, tries \\ 300) do
    cond do
      check.() -> :ok
      tries == 0 -> ExUnit.Assertions.flunk("condition was not met in time")
      true ->
        Process.sleep(10) # eww-ignore
        wait_until(check, tries - 1)
    end
  end
end
