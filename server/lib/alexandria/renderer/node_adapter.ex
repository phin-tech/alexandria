defmodule Alexandria.Renderer.NodeAdapter do
  @moduledoc """
  Invokes the Svelte SSR renderer CLI (`renderer/dist/cli.js`) via Node.js.

  Uses `Port.open/2` with `{:spawn_executable, ...}` and positional arguments
  (never interpolating user values into a shell command string) and delivers
  the JSON payload via a temporary file redirected to stdin so Node receives
  EOF cleanly without pipe deadlocks.
  """

  @behaviour Alexandria.Renderer

  @default_timeout_ms 15_000

  @impl true
  def render(ast, manifest \\ nil, opts \\ []) when is_map(ast) do
    node_bin = Keyword.get(opts, :node_bin) || Application.get_env(:alexandria, :node_bin)
    cli_path = Keyword.get(opts, :cli_path) || Application.get_env(:alexandria, :renderer_cli)

    timeout_ms =
      Keyword.get(opts, :timeout_ms) ||
        Application.get_env(:alexandria, :renderer_timeout_ms, @default_timeout_ms)

    with {:ok, node_exe} <- validate_node_bin(node_bin),
         {:ok, cli_file} <- validate_cli_path(cli_path),
         {:ok, payload} <- encode_payload(ast, manifest, opts) do
      run_renderer(node_exe, cli_file, [], payload, timeout_ms)
    end
  end

  def render_mermaid(source, opts \\ []) when is_binary(source) do
    node_bin = Keyword.get(opts, :node_bin) || Application.get_env(:alexandria, :node_bin)
    cli_path = Keyword.get(opts, :cli_path) || Application.get_env(:alexandria, :renderer_cli)

    timeout_ms =
      Keyword.get(opts, :timeout_ms) ||
        Application.get_env(:alexandria, :renderer_timeout_ms, @default_timeout_ms)

    with {:ok, node_exe} <- validate_node_bin(node_bin),
         {:ok, cli_file} <- validate_cli_path(cli_path) do
      run_renderer(node_exe, cli_file, ["--mermaid"], source, timeout_ms)
    end
  end

  defp validate_node_bin(nil), do: {:error, :node_not_found}

  defp validate_node_bin(path) when is_binary(path) do
    if File.exists?(path), do: {:ok, path}, else: {:error, {:node_not_found, path}}
  end

  defp validate_cli_path(nil), do: {:error, :renderer_cli_not_configured}

  defp validate_cli_path(path) when is_binary(path) do
    if File.regular?(path), do: {:ok, path}, else: {:error, {:renderer_cli_not_found, path}}
  end

  defp encode_payload(ast, manifest, opts) do
    options =
      %{
        "asset_base_url" => Keyword.get(opts, :asset_base_url, ""),
        "interactive" => Keyword.get(opts, :interactive, false)
      }
      |> maybe_put_reader_header(Keyword.get(opts, :reader_header))
      |> maybe_put_annotations(Keyword.get(opts, :annotations))
      |> maybe_put_global_glossary(Keyword.get(opts, :global_glossary))

    wrapper = %{
      "ast" => ast,
      "manifest" => manifest,
      "options" => options
    }

    case Jason.encode(wrapper) do
      {:ok, json} -> {:ok, json}
      {:error, reason} -> {:error, {:encode_failed, reason}}
    end
  end

  defp maybe_put_reader_header(options, header) when is_map(header) do
    Map.put(options, "reader_header", header)
  end

  defp maybe_put_reader_header(options, _), do: options

  defp maybe_put_annotations(options, list) when is_list(list) and list != [] do
    Map.put(options, "annotations", list)
  end

  defp maybe_put_annotations(options, _), do: options

  defp maybe_put_global_glossary(options, list) when is_list(list) and list != [] do
    Map.put(options, "global_glossary", list)
  end

  defp maybe_put_global_glossary(options, _), do: options

  defp run_renderer(node_exe, cli_file, extra_args, payload, timeout_ms) do
    suffix = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
    in_path = Path.join(System.tmp_dir!(), "alexandria_render_in_#{suffix}.tmp")
    err_path = Path.join(System.tmp_dir!(), "alexandria_render_err_#{suffix}.log")

    try do
      File.write!(in_path, payload)
      File.chmod!(in_path, 0o600)

      sh_exe = System.find_executable("sh") || "/bin/sh"

      {script, args} =
        case extra_args do
          [] ->
            {"exec \"$0\" \"$1\" < \"$2\" 2> \"$3\"", [node_exe, cli_file, in_path, err_path]}

          [flag] ->
            {"exec \"$0\" \"$1\" \"$4\" < \"$2\" 2> \"$3\"", [node_exe, cli_file, in_path, err_path, flag]}
        end

      port =
        Port.open(
          {:spawn_executable, sh_exe},
          [
            :binary,
            :exit_status,
            :use_stdio,
            :hide,
            args: ["-c", script | args]
          ]
        )

      deadline = System.monotonic_time(:millisecond) + timeout_ms
      collect_output(port, [], deadline, err_path)
    rescue
      e -> {:error, {:renderer_exception, Exception.message(e)}}
    after
      _ = File.rm(in_path)
      _ = File.rm(err_path)
    end
  end

  defp collect_output(port, acc, deadline, err_path) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, chunk}} ->
        collect_output(port, [chunk | acc], deadline, err_path)

      {^port, {:exit_status, 0}} ->
        html = acc |> Enum.reverse() |> IO.iodata_to_binary()

        if html == "" do
          {:error, :empty_render_output}
        else
          {:ok, html}
        end

      {^port, {:exit_status, status}} ->
        stderr =
          case File.read(err_path) do
            {:ok, content} -> String.trim(content)
            _ -> ""
          end

        {:error, {:renderer_exit, status, stderr}}
    after
      remaining ->
        safe_close_port(port)
        {:error, :renderer_timeout}
    end
  end

  defp safe_close_port(port) do
    if Port.info(port) != nil do
      Port.close(port)
    end
  rescue
    # The port closed by itself after the check above.
    ArgumentError -> :ok
  end
end
