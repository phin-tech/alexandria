package commands

import (
	"bytes"
	"encoding/json"
	"fmt"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/spf13/cobra"

	"github.com/phin-tech/alexandria/cli/internal/client"
	"github.com/phin-tech/alexandria/cli/internal/xmlcheck"
)

func newValidateCmd(state *appState) *cobra.Command {
	var (
		localOnly bool
		asJSON    bool
	)
	cmd := &cobra.Command{
		Use:   "validate <file|->",
		Short: "Validate semantic XML (v1.0) locally and optionally via the server",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			data, err := readInput(cmd, args[0])
			if err != nil {
				return err
			}
			localRes := xmlcheck.Validate(data)

			var serverRes *client.ValidateResponse
			var serverErr error
			if !localOnly && localRes.Valid {
				c, cErr := state.newClient()
				if cErr != nil {
					return cErr
				}
				serverRes, serverErr = c.ValidateXML(cmd.Context(), string(data))
			}

			valid := localRes.Valid && serverErr == nil && (serverRes == nil || serverRes.Valid)

			if asJSON {
				out := map[string]any{
					"valid": valid,
					"local": localRes,
				}
				if serverRes != nil {
					out["server"] = serverRes
				}
				if serverErr != nil {
					out["server_error"] = serverErr.Error()
				}
				if err := writeJSON(cmd.OutOrStdout(), out); err != nil {
					return err
				}
				if !valid {
					return fmt.Errorf("validation failed")
				}
				return nil
			}

			w := cmd.OutOrStdout()
			if !localRes.Valid {
				_, _ = fmt.Fprintf(w, "%s (%d error(s))\n", styleErr.Render("INVALID"), len(localRes.Errors))
				for _, e := range localRes.Errors {
					loc := e.Path
					if e.Line > 0 {
						loc = fmt.Sprintf("line %d %s", e.Line, e.Path)
					}
					_, _ = fmt.Fprintf(w, "  %s %s\n", styleDim.Render(loc+":"), e.Message)
				}
				return fmt.Errorf("validation failed")
			}

			if serverErr != nil {
				_, _ = fmt.Fprintf(w, "%s (local OK, server validation error: %v)\n", styleErr.Render("ERROR"), serverErr)
				return serverErr
			}

			if serverRes != nil && !serverRes.Valid {
				_, _ = fmt.Fprintf(w, "%s by server (%d error(s))\n", styleErr.Render("INVALID"), len(serverRes.Errors))
				for _, e := range serverRes.Errors {
					_, _ = fmt.Fprintf(w, "  %s\n", e.String())
				}
				return fmt.Errorf("server validation failed")
			}

			mode := "local + server"
			if localOnly {
				mode = "local"
			}
			_, _ = fmt.Fprintf(w, "%s (%s)\n", styleOK.Render("VALID"), mode)
			if localRes.Summary.Title != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Title", localRes.Summary.Title))
			}
			_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Sections", fmt.Sprintf("%d", localRes.Summary.Sections)))
			_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Nodes", fmt.Sprintf("%d", localRes.Summary.NodeCount)))
			if len(localRes.Summary.Tags) > 0 {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Tags", strings.Join(localRes.Summary.Tags, ", ")))
			}
			return nil
		},
	}
	cmd.Flags().BoolVar(&localOnly, "local-only", false, "Only run local XXE-safe validation without calling the server")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output result as JSON")
	return cmd
}

func newPublishCmd(state *appState) *cobra.Command {
	var (
		docID          string
		visibility     string
		slug           string
		contextFile    string
		provenanceFile string
		assetPaths     []string
		asJSON         bool
	)
	cmd := &cobra.Command{
		Use:   "publish <file|->",
		Short: "Publish a semantic XML document or a new immutable version",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			xmlBytes, err := readInput(cmd, args[0])
			if err != nil {
				return err
			}
			check := xmlcheck.Validate(xmlBytes)
			if !check.Valid {
				if asJSON {
					_ = writeJSON(cmd.OutOrStdout(), map[string]any{"valid": false, "errors": check.Errors})
				} else {
					_, _ = fmt.Fprintf(cmd.ErrOrStderr(), "%s local validation failed (%d error(s)):\n", styleErr.Render("ERROR"), len(check.Errors))
					for _, e := range check.Errors {
						_, _ = fmt.Fprintf(cmd.ErrOrStderr(), "  line %d %s: %s\n", e.Line, e.Path, e.Message)
					}
				}
				return fmt.Errorf("local XML validation failed")
			}

			if visibility != "" && visibility != "private" && visibility != "shared" {
				return fmt.Errorf("invalid --visibility %q (expected private or shared)", visibility)
			}

			req := client.PublishRequest{
				XML:        string(xmlBytes),
				Visibility: visibility,
				Slug:       slug,
			}

			if provenanceFile != "" {
				raw, err := os.ReadFile(provenanceFile)
				if err != nil {
					return fmt.Errorf("read provenance file %s: %w", provenanceFile, err)
				}
				if !json.Valid(raw) {
					return fmt.Errorf("provenance file %s is not valid JSON", provenanceFile)
				}
				req.Provenance = bytes.TrimSpace(raw)
			}

			if contextFile != "" {
				raw, err := os.ReadFile(contextFile)
				if err != nil {
					return fmt.Errorf("read context file %s: %w", contextFile, err)
				}
				trimmed := bytes.TrimSpace(raw)
				if !json.Valid(trimmed) {
					return fmt.Errorf("context file %s is not valid JSON", contextFile)
				}
				// Support either a raw context JSON array or a combined {provenance, context} file
				// (such as spec/examples/istio-manifest-context.json).
				if len(trimmed) > 0 && trimmed[0] == '{' {
					var combo struct {
						Provenance json.RawMessage `json:"provenance"`
						Context    json.RawMessage `json:"context"`
					}
					if err := json.Unmarshal(trimmed, &combo); err == nil && len(bytes.TrimSpace(combo.Context)) > 0 {
						req.Context = bytes.TrimSpace(combo.Context)
						if len(req.Provenance) == 0 && len(bytes.TrimSpace(combo.Provenance)) > 0 {
							req.Provenance = bytes.TrimSpace(combo.Provenance)
						}
					} else {
						req.Context = trimmed
					}
				} else {
					req.Context = trimmed
				}
			}

			for _, p := range assetPaths {
				data, err := os.ReadFile(p)
				if err != nil {
					return fmt.Errorf("read asset %s: %w", p, err)
				}
				name := filepath.Base(p)
				ct := mime.TypeByExtension(filepath.Ext(name))
				if ct == "" {
					ct = http.DetectContentType(data)
				}
				req.Assets = append(req.Assets, client.AssetUpload{
					Name:        name,
					ContentType: ct,
					Data:        data,
				})
			}

			c, err := state.newClient()
			if err != nil {
				return err
			}

			var res *client.PublishResponse
			if docID != "" {
				res, err = c.PublishVersion(cmd.Context(), docID, req)
			} else {
				res, err = c.PublishDocument(cmd.Context(), req)
			}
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
			_, _ = fmt.Fprintf(w, "%s\n", styleOK.Render("PUBLISHED"))
			if res.Document.ID != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Document", res.Document.ID))
			}
			if res.Document.Slug != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Slug", res.Document.Slug))
			}
			if res.Document.Title != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Title", res.Document.Title))
			} else if check.Summary.Title != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Title", check.Summary.Title))
			}
			ver := res.Version.Version
			if ver == 0 {
				ver = res.Document.EffectiveVersion()
			}
			if ver > 0 {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Version", fmt.Sprintf("v%d", ver)))
			}
			if res.Document.Visibility != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Visibility", formatVisibility(res.Document.Visibility)))
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&docID, "doc", "", "Existing document ID to publish a new immutable version")
	cmd.Flags().StringVar(&visibility, "visibility", "", "Visibility for new documents: private or shared")
	cmd.Flags().StringVar(&slug, "slug", "", "Optional slug for new documents")
	cmd.Flags().StringVar(&contextFile, "context", "", "JSON file containing context array or {provenance, context}")
	cmd.Flags().StringVar(&provenanceFile, "provenance", "", "JSON file containing provenance object")
	cmd.Flags().StringArrayVar(&assetPaths, "asset", nil, "Path to a binary asset file to attach (repeatable)")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output response as JSON")
	return cmd
}

func newGetCmd(state *appState) *cobra.Command {
	var (
		version string
		format  string
		outFile string
		reader  bool
	)
	cmd := &cobra.Command{
		Use:   "get <document-id>",
		Short: "Retrieve document metadata, source XML, rendered HTML, manifest, or AST",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			docID := args[0]
			c, err := state.newClient()
			if err != nil {
				return err
			}
			ctx := cmd.Context()
			var output []byte

			switch strings.ToLower(format) {
			case "meta":
				doc, err := c.GetDocument(ctx, docID)
				if err != nil {
					return err
				}
				b, err := json.MarshalIndent(doc, "", "  ")
				if err != nil {
					return err
				}
				output = append(b, '\n')

			case "source", "xml":
				src, err := c.GetSource(ctx, docID, version)
				if err != nil {
					return err
				}
				output = []byte(src)
				if !strings.HasSuffix(src, "\n") {
					output = append(output, '\n')
				}

			case "rendered", "html":
				html, err := c.GetRenderedWithOptions(ctx, docID, version, reader)
				if err != nil {
					return err
				}
				output = []byte(html)
				if !strings.HasSuffix(html, "\n") {
					output = append(output, '\n')
				}

			case "manifest":
				raw, err := c.GetManifest(ctx, docID, version)
				if err != nil {
					return err
				}
				output = []byte(prettyJSONBytes(raw) + "\n")

			case "ast":
				raw, err := c.GetAST(ctx, docID, version)
				if err != nil {
					return err
				}
				output = []byte(prettyJSONBytes(raw) + "\n")

			default:
				return fmt.Errorf("invalid --format %q (expected meta, source, rendered, manifest, or ast)", format)
			}

			if outFile != "" {
				if err := os.WriteFile(outFile, output, 0o644); err != nil {
					return fmt.Errorf("write %s: %w", outFile, err)
				}
				_, _ = fmt.Fprintf(cmd.ErrOrStderr(), "wrote %d bytes to %s\n", len(output), outFile)
				return nil
			}
			_, err = cmd.OutOrStdout().Write(output)
			return err
		},
	}
	cmd.Flags().StringVar(&version, "version", "latest", "Version number or \"latest\"")
	cmd.Flags().StringVar(&format, "format", "meta", "Output format: meta, source, rendered, manifest, ast")
	cmd.Flags().StringVar(&outFile, "out", "", "Write output to file instead of stdout")
	cmd.Flags().BoolVar(&reader, "reader", false, "Include standalone reader header (with --format rendered)")
	return cmd
}

func newListCmd(state *appState) *cobra.Command {
	var (
		query      string
		tag        string
		visibility string
		asJSON     bool
	)
	cmd := &cobra.Command{
		Use:   "list",
		Short: "List accessible documents",
		RunE: func(cmd *cobra.Command, _ []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			docs, err := c.ListDocuments(cmd.Context(), client.ListDocumentsOptions{
				Query:      query,
				Tag:        tag,
				Visibility: visibility,
			})
			if err != nil {
				return err
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), docs)
			}
			w := cmd.OutOrStdout()
			if len(docs) == 0 {
				_, _ = fmt.Fprintln(w, styleDim.Render("No documents found."))
				return nil
			}
			for _, d := range docs {
				title := d.Title
				if title == "" {
					title = d.ID
				}
				ver := fmt.Sprintf("v%d", d.EffectiveVersion())
				if d.EffectiveVersion() == 0 {
					ver = "v-"
				}
				tags := ""
				if len(d.Tags) > 0 {
					tags = "  " + styleDim.Render("#"+strings.Join(d.Tags, " #"))
				}
				_, _ = fmt.Fprintf(w, "%-18s  %-7s  %-4s  %s%s\n",
					styleAccent.Render(d.ID),
					formatVisibility(d.Visibility),
					styleDim.Render(ver),
					title,
					tags,
				)
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&query, "q", "", "Search query")
	cmd.Flags().StringVar(&tag, "tag", "", "Filter by tag")
	cmd.Flags().StringVar(&visibility, "visibility", "", "Filter by visibility (private or shared)")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	return cmd
}

func newVersionsCmd(state *appState) *cobra.Command {
	var asJSON bool
	cmd := &cobra.Command{
		Use:   "versions <document-id>",
		Short: "List immutable published versions for a document",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			versions, err := c.ListVersions(cmd.Context(), args[0])
			if err != nil {
				return err
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), versions)
			}
			w := cmd.OutOrStdout()
			if len(versions) == 0 {
				_, _ = fmt.Fprintln(w, styleDim.Render("No versions found."))
				return nil
			}
			for _, v := range versions {
				ts := v.EffectiveTimestamp()
				if ts == "" {
					ts = "-"
				}
				status := v.Status
				if status == "" {
					status = "-"
				}
				hash := v.SourceHash
				if len(hash) > 12 {
					hash = hash[:12]
				}
				_, _ = fmt.Fprintf(w, "v%-4d  %-10s  %-22s  %s\n",
					v.Version,
					status,
					styleDim.Render(ts),
					styleDim.Render(hash),
				)
			}
			return nil
		},
	}
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	return cmd
}

func newVisibilityCmd(state *appState) *cobra.Command {
	var asJSON bool
	cmd := &cobra.Command{
		Use:   "visibility <document-id> <private|shared>",
		Short: "Update document visibility",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			docID := args[0]
			vis := strings.ToLower(args[1])
			if vis != "private" && vis != "shared" {
				return fmt.Errorf("invalid visibility %q (expected private or shared)", args[1])
			}
			c, err := state.newClient()
			if err != nil {
				return err
			}
			doc, err := c.UpdateVisibility(cmd.Context(), docID, vis)
			if err != nil {
				return err
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), doc)
			}
			_, _ = fmt.Fprintf(cmd.OutOrStdout(), "%s %s -> %s\n",
				styleOK.Render("UPDATED"),
				doc.ID,
				formatVisibility(doc.Visibility),
			)
			return nil
		},
	}
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	return cmd
}

func newDiffCmd(state *appState) *cobra.Command {
	var fromVer int
	var toVer int
	var asJSON bool
	cmd := &cobra.Command{
		Use:   "diff <document-id>",
		Short: "Show unified line diff between two document versions",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			raw, err := c.RawGet(cmd.Context(), fmt.Sprintf("/api/v1/documents/%s/versions/%d/diff?from=%d", args[0], toVer, fromVer))
			if err != nil {
				return err
			}
			if asJSON {
				_, _ = cmd.OutOrStdout().Write(raw)
				_, _ = fmt.Fprintln(cmd.OutOrStdout())
				return nil
			}
			var parsed struct {
				UnifiedDiff string `json:"unified_diff"`
			}
			if err := json.Unmarshal(raw, &parsed); err != nil {
				return err
			}
			_, _ = fmt.Fprint(cmd.OutOrStdout(), parsed.UnifiedDiff)
			return nil
		},
	}
	cmd.Flags().IntVar(&fromVer, "from", 1, "Older version number")
	cmd.Flags().IntVar(&toVer, "to", 2, "Newer version number")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output full JSON diff payload")
	return cmd
}

func newRestoreCmd(state *appState) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "restore <document-id> <version>",
		Short: "Restore an older version as a new immutable version vN+1",
		Args:  cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			raw, err := c.RawPost(cmd.Context(), fmt.Sprintf("/api/v1/documents/%s/versions/%s/restore", args[0], args[1]), nil)
			if err != nil {
				return err
			}
			_, _ = fmt.Fprintf(cmd.OutOrStdout(), "%s %s\n", styleOK.Render("RESTORED"), strings.TrimSpace(string(raw)))
			return nil
		},
	}
	return cmd
}

func newForkCmd(state *appState) *cobra.Command {
	var folder string
	cmd := &cobra.Command{
		Use:   "fork <document-id>",
		Short: "Duplicate/fork a document or template into a new private document",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			payload := map[string]string{}
			if folder != "" {
				payload["folder"] = folder
			}
			body, _ := json.Marshal(payload)
			raw, err := c.RawPost(cmd.Context(), fmt.Sprintf("/api/v1/documents/%s/fork", args[0]), body)
			if err != nil {
				return err
			}
			_, _ = fmt.Fprintf(cmd.OutOrStdout(), "%s %s\n", styleOK.Render("FORKED"), strings.TrimSpace(string(raw)))
			return nil
		},
	}
	cmd.Flags().StringVar(&folder, "folder", "", "Optional destination folder")
	return cmd
}

func newShareCmd(state *appState) *cobra.Command {
	cmd := &cobra.Command{
		Use:   "share <document-id> <list|create|revoke>",
		Short: "Manage unlisted read-only capability share links",
	}
	listCmd := &cobra.Command{
		Use:  "list <document-id>",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			raw, err := c.RawGet(cmd.Context(), fmt.Sprintf("/api/v1/documents/%s/share-links", args[0]))
			if err != nil {
				return err
			}
			_, _ = fmt.Fprintln(cmd.OutOrStdout(), string(raw))
			return nil
		},
	}
	var label string
	var days int
	createCmd := &cobra.Command{
		Use:  "create <document-id>",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			payload := map[string]any{"label": label}
			if days > 0 {
				payload["expires_in_days"] = days
			}
			body, _ := json.Marshal(payload)
			raw, err := c.RawPost(cmd.Context(), fmt.Sprintf("/api/v1/documents/%s/share-links", args[0]), body)
			if err != nil {
				return err
			}
			_, _ = fmt.Fprintln(cmd.OutOrStdout(), string(raw))
			return nil
		},
	}
	createCmd.Flags().StringVar(&label, "label", "", "Optional label for the share link")
	createCmd.Flags().IntVar(&days, "expires-in-days", 30, "Expiry in days (0 = never)")
	revokeCmd := &cobra.Command{
		Use:  "revoke <document-id> <link-id>",
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			raw, err := c.RawDelete(cmd.Context(), fmt.Sprintf("/api/v1/documents/%s/share-links/%s", args[0], args[1]))
			if err != nil {
				return err
			}
			_, _ = fmt.Fprintln(cmd.OutOrStdout(), string(raw))
			return nil
		},
	}
	cmd.AddCommand(listCmd, createCmd, revokeCmd)
	return cmd
}
