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
    capabilities: [:tools, :resources]

  alias Alexandria.MCPServer.{Resources, Tools}

  component Tools.Validate, name: "alexandria_validate"
  component Tools.Publish, name: "alexandria_publish"
  component Tools.PublishMarkdown, name: "alexandria_publish_markdown"
  component Tools.PublishHtml, name: "alexandria_publish_html"
  component Tools.ListDocuments, name: "alexandria_list_documents"
  component Tools.GetDocument, name: "alexandria_get_document"
  component Tools.ListVersions, name: "alexandria_list_versions"
  component Tools.GetSource, name: "alexandria_get_source"
  component Tools.GetManifest, name: "alexandria_get_manifest"
  component Tools.GetAST, name: "alexandria_get_ast"
  component Tools.ListAnnotations, name: "alexandria_list_annotations"
  component Tools.CreateAnnotation, name: "alexandria_create_annotation"
  component Tools.WaitForFeedback, name: "alexandria_wait_for_feedback"
  component Tools.ReviewAnnotation, name: "alexandria_review_annotation"
  component Tools.IncorporateProposals, name: "alexandria_incorporate_proposals"
  component Tools.ApplyEdit, name: "alexandria_apply_edit"
  component Tools.ProposeSuggestion, name: "alexandria_propose_suggestion"
  component Tools.DiffVersions, name: "alexandria_diff_versions"
  component Tools.RestoreVersion, name: "alexandria_restore_version"
  component Tools.ForkDocument, name: "alexandria_fork_document"
  component Tools.ListBacklinks, name: "alexandria_list_backlinks"
  component Tools.AddDefinition, name: "alexandria_add_definition"
  component Tools.AddFootnote, name: "alexandria_add_footnote"
  component Tools.CreateSubpage, name: "alexandria_create_subpage"
  component Tools.ListGlobalGlossary, name: "alexandria_list_global_glossary"
  component Tools.ProposeGlobalDefinition, name: "alexandria_propose_global_definition"

  component Resources.DocumentPreview, name: "alexandria_document_preview"

  @impl true
  def init(_client_info, frame) do
    {:ok, frame}
  end
end
