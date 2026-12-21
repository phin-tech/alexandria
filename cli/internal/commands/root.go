package commands

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/spf13/cobra"

	"github.com/phin-tech/alexandria/cli/internal/client"
	"github.com/phin-tech/alexandria/cli/internal/config"
	"github.com/phin-tech/alexandria/cli/internal/mcp"
	"github.com/phin-tech/alexandria/cli/internal/tui"
)

const Version = "0.1.0"

type appState struct {
	flagURL    string
	flagToken  string
	flagConfig string
}

func (a *appState) configPath() (string, error) {
	if a.flagConfig != "" {
		return a.flagConfig, nil
	}
	return config.DefaultPath()
}

func (a *appState) loadConfig() (config.Config, string, error) {
	path, err := a.configPath()
	if err != nil {
		return config.Config{}, "", err
	}
	cfg, err := config.LoadFrom(path)
	if err != nil {
		return config.Config{}, path, err
	}
	return cfg, path, nil
}

func (a *appState) newClient() (*client.Client, error) {
	cfg, _, err := a.loadConfig()
	if err != nil {
		return nil, err
	}
	baseURL, token := config.Resolve(cfg, a.flagURL, a.flagToken)
	return client.New(baseURL, client.WithToken(token)), nil
}

// NewRootCmd constructs the complete Alexandria Cobra CLI.
func NewRootCmd() *cobra.Command {
	state := &appState{}

	root := &cobra.Command{
		Use:           "alexandria",
		Short:         "Publish, validate, and browse versioned semantic XML documents",
		Long:          "Alexandria is an AI-native knowledge publishing and collaboration platform.\nValidate semantic XML, publish immutable versions, browse documents interactively, or run an MCP stdio server.",
		SilenceUsage:  true,
		SilenceErrors: true,
	}

	root.PersistentFlags().StringVar(&state.flagURL, "url", "", "Alexandria server base URL (overrides ALEXANDRIA_URL and config)")
	root.PersistentFlags().StringVar(&state.flagToken, "token", "", "Bearer API token (overrides ALEXANDRIA_TOKEN and config)")
	root.PersistentFlags().StringVar(&state.flagConfig, "config", "", "Path to config file (default ~/.config/alexandria/config.json)")

	root.AddCommand(
		newValidateCmd(state),
		newPublishCmd(state),
		newGetCmd(state),
		newListCmd(state),
		newVersionsCmd(state),
		newDiffCmd(state),
		newRestoreCmd(state),
		newForkCmd(state),
		newShareCmd(state),
		newVisibilityCmd(state),
		newCollaboratorsCmd(state),
		newAnnotationsCmd(state),
		newAnnotateCmd(state),
		newReviewCmd(state),
		newIncorporateCmd(state),
		newAgentWatchCmd(state),
		newRegisterCmd(state),
		newLoginCmd(state),
		newTokenCmd(state),
		newBrowseCmd(state),
		newMCPCmd(state),
		newVersionCmd(),
	)
	return root
}

func newBrowseCmd(state *appState) *cobra.Command {
	return &cobra.Command{
		Use:   "browse",
		Short: "Open the interactive Bubble Tea document browser",
		RunE: func(cmd *cobra.Command, _ []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			return tui.Run(c)
		},
	}
}

func newMCPCmd(state *appState) *cobra.Command {
	return &cobra.Command{
		Use:   "mcp",
		Short: "Run the Alexandria MCP server over stdio (newline-delimited JSON-RPC 2.0)",
		RunE: func(cmd *cobra.Command, _ []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			srv := mcp.NewServer(c, cmd.InOrStdin(), cmd.OutOrStdout(), cmd.ErrOrStderr())
			return srv.Serve(cmd.Context())
		},
	}
}

func newVersionCmd() *cobra.Command {
	return &cobra.Command{
		Use:   "version",
		Short: "Print CLI version information",
		Run: func(cmd *cobra.Command, _ []string) {
			_, _ = fmt.Fprintf(cmd.OutOrStdout(), "%s %s\n", styleBrand.Render("alexandria"), Version)
		},
	}
}

func readInput(cmd *cobra.Command, target string) ([]byte, error) {
	if target == "-" {
		data, err := io.ReadAll(io.LimitReader(cmd.InOrStdin(), 64*1024*1024))
		if err != nil {
			return nil, fmt.Errorf("read stdin: %w", err)
		}
		return data, nil
	}
	data, err := os.ReadFile(target)
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", target, err)
	}
	return data, nil
}

func writeJSON(w io.Writer, v any) error {
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	return enc.Encode(v)
}

func prettyJSONBytes(raw []byte) string {
	var buf bytes.Buffer
	if err := json.Indent(&buf, bytes.TrimSpace(raw), "", "  "); err != nil {
		return string(bytes.TrimSpace(raw))
	}
	return buf.String()
}

func readPassword(cmd *cobra.Command, fromStdin bool) (string, error) {
	if fromStdin {
		data, err := io.ReadAll(cmd.InOrStdin())
		if err != nil {
			return "", fmt.Errorf("read password from stdin: %w", err)
		}
		pw := strings.TrimRight(string(data), "\r\n")
		if pw == "" {
			return "", fmt.Errorf("password from stdin is empty")
		}
		return pw, nil
	}
	if env := os.Getenv("ALEXANDRIA_PASSWORD"); env != "" {
		return env, nil
	}
	return "", fmt.Errorf("password required: pass --password-stdin or set ALEXANDRIA_PASSWORD")
}
