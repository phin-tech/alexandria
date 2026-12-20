package commands

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/spf13/cobra"

	"github.com/phin-tech/alexandria/cli/internal/client"
)

func isValidRole(role string) bool {
	switch role {
	case "author", "editor", "commenter", "viewer":
		return true
	default:
		return false
	}
}

func isValidAnnotationKind(kind string) bool {
	switch kind {
	case "comment", "definition", "footnote", "revision":
		return true
	default:
		return false
	}
}

func isValidAnnotationStatus(status string) bool {
	switch status {
	case "open", "accepted", "revised", "rejected":
		return true
	default:
		return false
	}
}

func newCollaboratorsCmd(state *appState) *cobra.Command {
	var asJSON bool
	cmd := &cobra.Command{
		Use:   "collaborators <doc-id> <list|set|remove> ...",
		Short: "Manage document collaborators and roles",
		Long: `Manage document collaborators and their roles (author, editor, commenter, viewer).

Subcommands:
  collaborators <doc-id> list
  collaborators <doc-id> set <email> <author|editor|commenter|viewer>
  collaborators <doc-id> remove <user-id>`,
		Args: cobra.MinimumNArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			docID := args[0]
			sub := strings.ToLower(args[1])

			c, err := state.newClient()
			if err != nil {
				return err
			}
			ctx := cmd.Context()
			w := cmd.OutOrStdout()

			switch sub {
			case "list":
				if len(args) != 2 {
					return fmt.Errorf("usage: collaborators <doc-id> list")
				}
				res, err := c.ListCollaborators(ctx, docID)
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				if res.Owner != nil {
					ownerName := res.Owner.Email
					if res.Owner.Name != "" {
						ownerName = fmt.Sprintf("%s (%s)", res.Owner.Name, res.Owner.Email)
					}
					_, _ = fmt.Fprintf(w, "%-16s  %-10s  %s  %s\n",
						styleAccent.Render(res.Owner.UserID),
						styleOK.Render(res.Owner.Role),
						ownerName,
						styleDim.Render("[owner]"),
					)
				}
				if len(res.Collaborators) == 0 && res.Owner == nil {
					_, _ = fmt.Fprintln(w, styleDim.Render("No collaborators found."))
					return nil
				}
				for _, col := range res.Collaborators {
					name := col.Email
					if col.Name != "" {
						name = fmt.Sprintf("%s (%s)", col.Name, col.Email)
					}
					_, _ = fmt.Fprintf(w, "%-16s  %-10s  %s\n",
						styleAccent.Render(col.UserID),
						col.Role,
						name,
					)
				}
				return nil

			case "set":
				if len(args) != 4 {
					return fmt.Errorf("usage: collaborators <doc-id> set <email> <author|editor|commenter|viewer>")
				}
				email := args[2]
				role := strings.ToLower(args[3])
				if !isValidRole(role) {
					return fmt.Errorf("invalid role %q (expected author, editor, commenter, or viewer)", args[3])
				}
				col, err := c.SetCollaborator(ctx, docID, email, role)
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, col)
				}
				_, _ = fmt.Fprintf(w, "%s %s -> %s\n",
					styleOK.Render("UPDATED"),
					col.Email,
					col.Role,
				)
				return nil

			case "remove":
				if len(args) != 3 {
					return fmt.Errorf("usage: collaborators <doc-id> remove <user-id>")
				}
				userID := args[2]
				if err := c.RemoveCollaborator(ctx, docID, userID); err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, map[string]any{
						"removed":     true,
						"document_id": docID,
						"user_id":     userID,
					})
				}
				_, _ = fmt.Fprintf(w, "%s %s from %s\n",
					styleOK.Render("REMOVED"),
					userID,
					docID,
				)
				return nil

			default:
				return fmt.Errorf("unknown collaborators subcommand %q (expected list, set, or remove)", args[1])
			}
		},
	}
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	return cmd
}

func newAnnotationsCmd(state *appState) *cobra.Command {
	var (
		status  string
		kind    string
		nodeID  string
		version int
		asJSON  bool
	)
	cmd := &cobra.Command{
		Use:   "annotations <doc-id>",
		Short: "List annotations and proposals on a document",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			statusNorm := strings.ToLower(status)
			if statusNorm != "" && !isValidAnnotationStatus(statusNorm) {
				return fmt.Errorf("invalid --status %q (expected open, accepted, revised, or rejected)", status)
			}
			kindNorm := strings.ToLower(kind)
			if kindNorm != "" && !isValidAnnotationKind(kindNorm) {
				return fmt.Errorf("invalid --kind %q (expected comment, definition, footnote, or revision)", kind)
			}

			c, err := state.newClient()
			if err != nil {
				return err
			}
			anns, err := c.ListAnnotations(cmd.Context(), args[0], client.ListAnnotationsOptions{
				Status:  statusNorm,
				Kind:    kindNorm,
				NodeID:  nodeID,
				Version: version,
			})
			if err != nil {
				return err
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), anns)
			}
			w := cmd.OutOrStdout()
			if len(anns) == 0 {
				_, _ = fmt.Fprintln(w, styleDim.Render("No annotations found."))
				return nil
			}
			for _, a := range anns {
				label := a.Kind
				if a.Term != "" {
					label = fmt.Sprintf("%s:%s", a.Kind, a.Term)
				} else if a.Title != "" {
					label = fmt.Sprintf("%s:%s", a.Kind, a.Title)
				}
				body := strings.ReplaceAll(strings.TrimSpace(a.Body), "\n", " ")
				if len(body) > 80 {
					body = body[:77] + "..."
				}
				_, _ = fmt.Fprintf(w, "%-16s  %-9s  %-18s  %-14s  %s\n",
					styleAccent.Render(a.ID),
					a.Status,
					label,
					styleDim.Render(a.NodeID),
					body,
				)
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&status, "status", "", "Filter by status (open, accepted, revised, rejected)")
	cmd.Flags().StringVar(&kind, "kind", "", "Filter by kind (comment, definition, footnote, revision)")
	cmd.Flags().StringVar(&nodeID, "node", "", "Filter by node ID")
	cmd.Flags().IntVar(&version, "version", 0, "Filter by document version number")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	return cmd
}

func newAnnotateCmd(state *appState) *cobra.Command {
	var (
		nodeID  string
		kind    string
		term    string
		title   string
		quote   string
		body    string
		version int
		agent   string
		model   string
		harness string
		asJSON  bool
	)
	cmd := &cobra.Command{
		Use:   "annotate <doc-id>",
		Short: "Create an annotation or proposal anchored to a document node",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			kindNorm := strings.ToLower(kind)
			if !isValidAnnotationKind(kindNorm) {
				return fmt.Errorf("invalid --kind %q (expected comment, definition, footnote, or revision)", kind)
			}
			if kindNorm == "definition" && strings.TrimSpace(term) == "" {
				return fmt.Errorf("--term is required when --kind is definition")
			}

			req := client.CreateAnnotationRequest{
				NodeID:      nodeID,
				Version:     version,
				AnchorQuote: quote,
				Kind:        kindNorm,
				Term:        term,
				Title:       title,
				Body:        body,
			}
			if agent != "" || model != "" || harness != "" {
				req.Origin = &client.AnnotationOrigin{
					Agent:   agent,
					Model:   model,
					Harness: harness,
				}
			}

			c, err := state.newClient()
			if err != nil {
				return err
			}
			ann, err := c.CreateAnnotation(cmd.Context(), args[0], req)
			if err != nil {
				return err
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), ann)
			}
			w := cmd.OutOrStdout()
			_, _ = fmt.Fprintf(w, "%s\n", styleOK.Render("CREATED"))
			if ann.ID != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Annotation", ann.ID))
			}
			_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Kind", ann.Kind))
			_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Node", ann.NodeID))
			if ann.Status != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Status", ann.Status))
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&nodeID, "node", "", "Target document node ID (required)")
	cmd.Flags().StringVar(&kind, "kind", "comment", "Annotation kind: comment, definition, footnote, revision")
	cmd.Flags().StringVar(&term, "term", "", "Term being defined (required when --kind=definition)")
	cmd.Flags().StringVar(&title, "title", "", "Optional heading for footnotes/revisions")
	cmd.Flags().StringVar(&quote, "quote", "", "Optional quoted anchor text")
	cmd.Flags().StringVar(&body, "body", "", "Annotation or proposal body text (required)")
	cmd.Flags().IntVar(&version, "version", 0, "Originating document version number")
	cmd.Flags().StringVar(&agent, "agent", "", "Optional originating agent name")
	cmd.Flags().StringVar(&model, "model", "", "Optional originating model name")
	cmd.Flags().StringVar(&harness, "harness", "", "Optional originating agent harness")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	_ = cmd.MarkFlagRequired("node")
	_ = cmd.MarkFlagRequired("body")
	return cmd
}

func newReviewCmd(state *appState) *cobra.Command {
	var (
		status string
		note   string
		body   string
		term   string
		title  string
		asJSON bool
	)
	cmd := &cobra.Command{
		Use:   "review <doc-id> <annotation-id>",
		Short: "Review an annotation or proposal (accept, revise, reject, or reopen)",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			statusNorm := strings.ToLower(status)
			if !isValidAnnotationStatus(statusNorm) {
				return fmt.Errorf("invalid --status %q (expected accepted, revised, rejected, or open)", status)
			}

			c, err := state.newClient()
			if err != nil {
				return err
			}
			ann, err := c.ReviewAnnotation(cmd.Context(), args[0], args[1], client.ReviewAnnotationRequest{
				Status:          statusNorm,
				ReviewerNote:    note,
				ResolutionBody:  body,
				ResolutionTerm:  term,
				ResolutionTitle: title,
			})
			if err != nil {
				return err
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), ann)
			}
			_, _ = fmt.Fprintf(cmd.OutOrStdout(), "%s %s -> %s\n",
				styleOK.Render("REVIEWED"),
				ann.ID,
				ann.Status,
			)
			return nil
		},
	}
	cmd.Flags().StringVar(&status, "status", "", "Review status: accepted, revised, rejected, open (required)")
	cmd.Flags().StringVar(&note, "note", "", "Optional reviewer note")
	cmd.Flags().StringVar(&body, "body", "", "Optional revised resolution body")
	cmd.Flags().StringVar(&term, "term", "", "Optional revised resolution term")
	cmd.Flags().StringVar(&title, "title", "", "Optional revised resolution title")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	_ = cmd.MarkFlagRequired("status")
	return cmd
}

func newIncorporateCmd(state *appState) *cobra.Command {
	var (
		ids    []string
		asJSON bool
	)
	cmd := &cobra.Command{
		Use:   "incorporate <doc-id>",
		Short: "Incorporate accepted/revised proposals into a new immutable version",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			var cleanIDs []string
			for _, id := range ids {
				if trimmed := strings.TrimSpace(id); trimmed != "" {
					cleanIDs = append(cleanIDs, trimmed)
				}
			}

			c, err := state.newClient()
			if err != nil {
				return err
			}
			res, err := c.IncorporateProposals(cmd.Context(), args[0], client.IncorporateRequest{
				AnnotationIDs: cleanIDs,
			})
			if err != nil {
				return err
			}
			if asJSON {
				if len(res.Raw) > 0 {
					_, _ = fmt.Fprintln(cmd.OutOrStdout(), prettyJSONBytes(res.Raw))
					return nil
				}
				return writeJSON(cmd.OutOrStdout(), res)
			}
			w := cmd.OutOrStdout()
			_, _ = fmt.Fprintf(w, "%s\n", styleOK.Render("INCORPORATED"))
			if res.Document.ID != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Document", res.Document.ID))
			}
			ver := res.Version.Version
			if ver == 0 {
				ver = res.Document.EffectiveVersion()
			}
			if ver > 0 {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Version", fmt.Sprintf("v%d", ver)))
			}
			return nil
		},
	}
	cmd.Flags().StringSliceVar(&ids, "ids", nil, "Comma-separated annotation IDs to incorporate (default: all eligible)")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output response as JSON")
	return cmd
}

func newDraftCmd(state *appState) *cobra.Command {
	var (
		text           string
		parentID       string
		nodeID         string
		term           string
		title          string
		language       string
		direction      string
		agent          string
		provenanceFlag string
		asJSON         bool
	)

	cmd := &cobra.Command{
		Use:   "draft <doc-id> <get|edit|insert|move|delete|undo|redo|publish> ...",
		Short: "Inspect and collaboratively edit a Grove CRDT working draft",
		Long: `Inspect, edit, and publish a collaborative Grove CRDT working draft.

Subcommands:
  draft <doc-id> get
  draft <doc-id> edit <node-id> --text "..."
  draft <doc-id> insert <block-type> --text "..." [--parent <id>] [--node <id>] [--term <term>] [--title <title>] [--language <lang>]
  draft <doc-id> move <node-id> (--direction up|down | --parent <id>)
  draft <doc-id> delete <node-id>
  draft <doc-id> undo
  draft <doc-id> redo
  draft <doc-id> publish [--provenance <json|file>]`,
		Args: cobra.MinimumNArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			docID := args[0]
			sub := strings.ToLower(args[1])

			c, err := state.newClient()
			if err != nil {
				return err
			}
			ctx := cmd.Context()
			w := cmd.OutOrStdout()

			meta := map[string]any(nil)
			if strings.TrimSpace(agent) != "" {
				meta = map[string]any{"agent": agent, "actor": agent}
			}

			switch sub {
			case "get":
				if len(args) != 2 {
					return fmt.Errorf("usage: draft <doc-id> get")
				}
				res, err := c.GetDraft(ctx, docID)
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				printDraftSnapshot(w, res.Draft)
				return nil

			case "edit":
				if len(args) != 3 {
					return fmt.Errorf("usage: draft <doc-id> edit <node-id> --text \"...\"")
				}
				if !cmd.Flags().Changed("text") {
					return fmt.Errorf("--text is required for draft edit")
				}
				res, err := c.ApplyDraftOp(ctx, docID, client.DraftOpRequest{
					Op:     "update_text",
					NodeID: args[2],
					Text:   text,
					Meta:   meta,
				})
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				_, _ = fmt.Fprintf(w, "%s rev %d (%s)\n", styleOK.Render("UPDATED"), res.Draft.Revision, args[2])
				return nil

			case "insert":
				if len(args) != 3 {
					return fmt.Errorf("usage: draft <doc-id> insert <block-type> --text \"...\"")
				}
				blockType := strings.ToLower(args[2])
				props := map[string]any{}
				if term != "" {
					props["term"] = term
				}
				if title != "" {
					props["title"] = title
				}
				if language != "" {
					props["language"] = language
				}
				req := client.DraftOpRequest{
					Op:        "insert_block",
					BlockType: blockType,
					NodeID:    nodeID,
					ParentID:  parentID,
					Text:      text,
					Meta:      meta,
				}
				if len(props) > 0 {
					req.Props = props
				}
				res, err := c.ApplyDraftOp(ctx, docID, req)
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				_, _ = fmt.Fprintf(w, "%s rev %d (%s)\n", styleOK.Render("INSERTED"), res.Draft.Revision, blockType)
				return nil

			case "move":
				if len(args) != 3 {
					return fmt.Errorf("usage: draft <doc-id> move <node-id> (--direction up|down | --parent <id>)")
				}
				dir := strings.ToLower(strings.TrimSpace(direction))
				if dir == "" && strings.TrimSpace(parentID) == "" {
					return fmt.Errorf("draft move requires either --direction up|down or --parent <id>")
				}
				if dir != "" && dir != "up" && dir != "down" {
					return fmt.Errorf("invalid --direction %q (expected up or down)", direction)
				}
				res, err := c.ApplyDraftOp(ctx, docID, client.DraftOpRequest{
					Op:        "move_node",
					NodeID:    args[2],
					Direction: dir,
					ParentID:  parentID,
					Meta:      meta,
				})
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				_, _ = fmt.Fprintf(w, "%s rev %d (%s)\n", styleOK.Render("MOVED"), res.Draft.Revision, args[2])
				return nil

			case "delete":
				if len(args) != 3 {
					return fmt.Errorf("usage: draft <doc-id> delete <node-id>")
				}
				res, err := c.ApplyDraftOp(ctx, docID, client.DraftOpRequest{
					Op:     "delete_node",
					NodeID: args[2],
					Meta:   meta,
				})
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				_, _ = fmt.Fprintf(w, "%s rev %d (%s)\n", styleOK.Render("DELETED"), res.Draft.Revision, args[2])
				return nil

			case "undo":
				if len(args) != 2 {
					return fmt.Errorf("usage: draft <doc-id> undo")
				}
				res, err := c.ApplyDraftOp(ctx, docID, client.DraftOpRequest{Op: "undo", Meta: meta})
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				_, _ = fmt.Fprintf(w, "%s rev %d\n", styleOK.Render("UNDONE"), res.Draft.Revision)
				return nil

			case "redo":
				if len(args) != 2 {
					return fmt.Errorf("usage: draft <doc-id> redo")
				}
				res, err := c.ApplyDraftOp(ctx, docID, client.DraftOpRequest{Op: "redo", Meta: meta})
				if err != nil {
					return err
				}
				if asJSON {
					return writeJSON(w, res)
				}
				_, _ = fmt.Fprintf(w, "%s rev %d\n", styleOK.Render("REDONE"), res.Draft.Revision)
				return nil

			case "publish":
				if len(args) != 2 {
					return fmt.Errorf("usage: draft <doc-id> publish [--provenance <json|file>]")
				}
				var prov json.RawMessage
				if trimmed := strings.TrimSpace(provenanceFlag); trimmed != "" {
					if strings.HasPrefix(trimmed, "{") {
						if !json.Valid([]byte(trimmed)) {
							return fmt.Errorf("--provenance is not valid JSON")
						}
						prov = json.RawMessage(trimmed)
					} else {
						raw, err := os.ReadFile(trimmed)
						if err != nil {
							return fmt.Errorf("read provenance file %s: %w", trimmed, err)
						}
						if !json.Valid(raw) {
							return fmt.Errorf("provenance file %s is not valid JSON", trimmed)
						}
						prov = json.RawMessage(raw)
					}
				}
				res, err := c.PublishDraft(ctx, docID, client.DraftPublishRequest{
					Provenance: prov,
				})
				if err != nil {
					return err
				}
				if asJSON {
					if len(res.Raw) > 0 {
						_, _ = fmt.Fprintln(w, prettyJSONBytes(res.Raw))
						return nil
					}
					return writeJSON(w, res)
				}
				_, _ = fmt.Fprintf(w, "%s\n", styleOK.Render("PUBLISHED"))
				if res.Document.ID != "" {
					_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Document", res.Document.ID))
				}
				ver := res.Version.Version
				if ver == 0 {
					ver = res.Document.EffectiveVersion()
				}
				if ver > 0 {
					_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Version", fmt.Sprintf("v%d", ver)))
				}
				return nil

			default:
				return fmt.Errorf("unknown draft subcommand %q (expected get, edit, insert, move, delete, undo, redo, or publish)", args[1])
			}
		},
	}

	cmd.Flags().StringVar(&text, "text", "", "Text content for edit or insert")
	cmd.Flags().StringVar(&parentID, "parent", "", "Parent section ID for insert or move")
	cmd.Flags().StringVar(&nodeID, "node", "", "Explicit node ID for insert")
	cmd.Flags().StringVar(&term, "term", "", "Term attribute for insert (e.g. definition)")
	cmd.Flags().StringVar(&title, "title", "", "Title attribute for insert (e.g. callout)")
	cmd.Flags().StringVar(&language, "language", "", "Language attribute for insert (e.g. code)")
	cmd.Flags().StringVar(&direction, "direction", "", "Sibling move direction: up or down")
	cmd.Flags().StringVar(&agent, "agent", "", "Optional agent name for operation audit trail")
	cmd.Flags().StringVar(&provenanceFlag, "provenance", "", "Inline JSON object or file path containing provenance for publish")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output response as JSON")
	return cmd
}

func printDraftSnapshot(w io.Writer, snap client.DraftSnapshot) {
	status := styleOK.Render("valid")
	if !snap.Valid {
		status = styleErr.Render(fmt.Sprintf("invalid (%d errors)", len(snap.ValidationErrors)))
	}
	_, _ = fmt.Fprintf(w, "%s\n", formatKV("Document", snap.DocumentID))
	_, _ = fmt.Fprintf(w, "%s\n", formatKV("Revision", fmt.Sprintf("%d", snap.Revision)))
	_, _ = fmt.Fprintf(w, "%s\n", formatKV("Base Version", fmt.Sprintf("v%d", snap.BaseVersion)))
	_, _ = fmt.Fprintf(w, "%s\n", formatKV("Validation", status))

	if len(snap.Presence) > 0 {
		names := make([]string, 0, len(snap.Presence))
		for _, p := range snap.Presence {
			name, _ := p["name"].(string)
			kind, _ := p["kind"].(string)
			if name == "" {
				name = "Collaborator"
			}
			if kind != "" {
				names = append(names, fmt.Sprintf("%s (%s)", name, kind))
			} else {
				names = append(names, name)
			}
		}
		_, _ = fmt.Fprintf(w, "%s\n", formatKV("Presence", strings.Join(names, ", ")))
	} else {
		_, _ = fmt.Fprintf(w, "%s\n", formatKV("Presence", "none"))
	}

	if !snap.Valid && len(snap.ValidationErrors) > 0 {
		_, _ = fmt.Fprintln(w, "Errors:")
		for _, e := range snap.ValidationErrors {
			_, _ = fmt.Fprintf(w, "  - %s\n", e.String())
		}
	}

	_, _ = fmt.Fprintln(w, "Outline:")
	if len(snap.Outline) == 0 {
		_, _ = fmt.Fprintln(w, styleDim.Render("  (empty)"))
		return
	}
	for _, n := range snap.Outline {
		indent := strings.Repeat("  ", n.Depth+1)
		preview := draftNodePreview(n)
		if preview != "" {
			_, _ = fmt.Fprintf(w, "%s%s [%s] %s\n", indent, styleAccent.Render(n.ID), n.Type, preview)
		} else {
			_, _ = fmt.Fprintf(w, "%s%s [%s]\n", indent, styleAccent.Render(n.ID), n.Type)
		}
	}
}

func draftNodePreview(n client.DraftNode) string {
	var raw string
	switch n.Type {
	case "section":
		raw, _ = n.Attrs["heading"].(string)
	case "code":
		raw, _ = n.Attrs["content"].(string)
	case "definition":
		t, _ := n.Attrs["term"].(string)
		m, _ := n.Attrs["meaning"].(string)
		if t != "" && m != "" {
			raw = t + ": " + m
		} else if t != "" {
			raw = t
		} else {
			raw = m
		}
	case "callout":
		t, _ := n.Attrs["title"].(string)
		b, _ := n.Attrs["body"].(string)
		if t != "" && b != "" {
			raw = t + ": " + b
		} else if t != "" {
			raw = t
		} else {
			raw = b
		}
	case "quote":
		raw, _ = n.Attrs["body"].(string)
	case "figure":
		raw, _ = n.Attrs["alt"].(string)
	case "comparison":
		raw, _ = n.Attrs["label"].(string)
	case "table":
		raw, _ = n.Attrs["caption"].(string)
	case "chart":
		raw, _ = n.Attrs["title"].(string)
	default:
		raw, _ = n.Attrs["text"].(string)
	}
	clean := strings.ReplaceAll(strings.TrimSpace(raw), "\n", " ")
	if len(clean) > 72 {
		return clean[:69] + "..."
	}
	return clean
}
