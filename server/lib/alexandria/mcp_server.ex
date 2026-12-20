defmodule Alexandria.MCPServer do
  @moduledoc """
  Alexandria MCP server built on `anubis_mcp` (`Anubis.Server`).

  Mounted in `AlexandriaWeb.Router` at `/mcp` via
  `Anubis.Server.Transport.StreamableHTTP.Plug`. Request `conn.assigns`
  (including `:current_user` and `:auth_method` from `AlexandriaWeb.Plugs.Auth`)
  are forwarded automatically into `frame.assigns` on every tool call.
  """

  use Anubis.Server,
    name: "alexandria-server",
    version: "1.0.0",
    capabilities: [:tools]

  alias Alexandria.MCPServer.Tools

  component Tools.Validate, name: "alexandria_validate"
  component Tools.Publish, name: "alexandria_publish"
  component Tools.ListDocuments, name: "alexandria_list_documents"
  component Tools.GetDocument, name: "alexandria_get_document"
  component Tools.ListVersions, name: "alexandria_list_versions"
  component Tools.GetSource, name: "alexandria_get_source"
  component Tools.GetManifest, name: "alexandria_get_manifest"
  component Tools.GetAST, name: "alexandria_get_ast"
  component Tools.ListAnnotations, name: "alexandria_list_annotations"
  component Tools.CreateAnnotation, name: "alexandria_create_annotation"
  component Tools.ReviewAnnotation, name: "alexandria_review_annotation"
  component Tools.IncorporateProposals, name: "alexandria_incorporate_proposals"
  component Tools.GetDraft, name: "alexandria_get_draft"
  component Tools.ApplyDraftOp, name: "alexandria_apply_draft_op"
  component Tools.PublishDraft, name: "alexandria_publish_draft"
  component Tools.ApplyEdit, name: "alexandria_apply_edit"
  component Tools.ProposeSuggestion, name: "alexandria_propose_suggestion"

  @impl true
  def init(_client_info, frame) do
    {:ok, frame}
  end
end
