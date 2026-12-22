defmodule AlexandriaWeb.API.ValidateController do
  use AlexandriaWeb, :controller

  alias Alexandria.Publishing

  plug AlexandriaWeb.Plugs.RateLimit, :validate when action == :create

  @max_xml_body 6 * 1024 * 1024

  def create(conn, %{"xml" => xml}) when is_binary(xml) do
    validate_and_respond(conn, xml)
  end

  def create(conn, %{"markdown" => markdown} = params) when is_binary(markdown) do
    validate_markdown_and_respond(conn, markdown, params)
  end

  def create(conn, _params) do
    content_type =
      conn
      |> get_req_header("content-type")
      |> List.first("")
      |> String.downcase()

    cond do
      String.contains?(content_type, "markdown") ->
        case Plug.Conn.read_body(conn, length: @max_xml_body) do
          {:ok, body, conn} ->
            validate_markdown_and_respond(conn, body, %{})

          {:more, _partial, conn} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{
              valid: false,
              errors: [
                %{
                  code: "size_limit_exceeded",
                  message: "Markdown exceeds maximum size of 5 MiB",
                  path: "/",
                  line: nil
                }
              ]
            })

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{valid: false, errors: [%{code: "read_error", message: inspect(reason), path: "/", line: nil}]})
        end

      String.contains?(content_type, "xml") ->
        case Plug.Conn.read_body(conn, length: @max_xml_body) do
          {:ok, body, conn} ->
            validate_and_respond(conn, body)

          {:more, _partial, conn} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{
              valid: false,
              errors: [
                %{
                  code: "size_limit_exceeded",
                  message: "XML exceeds maximum size of 5 MiB",
                  path: "/",
                  line: nil
                }
              ]
            })

          {:error, reason} ->
            conn
            |> put_status(:bad_request)
            |> json(%{valid: false, errors: [%{code: "read_error", message: inspect(reason), path: "/", line: nil}]})
        end

      true ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          valid: false,
          errors: [
            %{
              code: "missing_input",
              message: ~s(Provide XML or Markdown as body or JSON {"xml": "..."} / {"markdown": "..."}),
              path: "/",
              line: nil
            }
          ]
        })
    end
  end

  defp validate_markdown_and_respond(conn, markdown, params) do
    case Publishing.validate_markdown(markdown, params) do
      {:ok, result} ->
        ast = result.ast

        json(conn, %{
          valid: true,
          format: "markdown",
          schema_version: ast["version"],
          id: ast["id"],
          title: ast["title"],
          subtitle: ast["subtitle"],
          summary: result.summary_text,
          meta: ast["meta"],
          node_count: result.node_count,
          content_sha256: result.content_sha256,
          section_count: length(ast["sections"]),
          reference_count: length(ast["references"])
        })

      {:error, errors} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{valid: false, errors: errors})
    end
  end

  defp validate_and_respond(conn, xml) do
    case Publishing.validate_xml(xml) do
      {:ok, result} ->
        ast = result.ast

        json(conn, %{
          valid: true,
          schema_version: ast["version"],
          id: ast["id"],
          title: ast["title"],
          subtitle: ast["subtitle"],
          summary: result.summary_text,
          meta: ast["meta"],
          node_count: result.node_count,
          content_sha256: result.content_sha256,
          section_count: length(ast["sections"]),
          reference_count: length(ast["references"])
        })

      {:error, errors} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{valid: false, errors: errors})
    end
  end
end
