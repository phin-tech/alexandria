package commands

import (
	"fmt"

	"github.com/spf13/cobra"

	"github.com/phin-tech/alexandria/cli/internal/client"
	"github.com/phin-tech/alexandria/cli/internal/config"
)

func newRegisterCmd(state *appState) *cobra.Command {
	var (
		email         string
		name          string
		passwordStdin bool
		save          bool
		asJSON        bool
	)
	cmd := &cobra.Command{
		Use:   "register",
		Short: "Register a local user account and issue an initial API token",
		RunE: func(cmd *cobra.Command, _ []string) error {
			if email == "" {
				return fmt.Errorf("--email is required")
			}
			password, err := readPassword(cmd, passwordStdin)
			if err != nil {
				return err
			}
			c, err := state.newClient()
			if err != nil {
				return err
			}
			res, err := c.Register(cmd.Context(), client.RegisterRequest{
				Email:    email,
				Name:     name,
				Password: password,
			})
			if err != nil {
				return err
			}
			if save && res.Token != "" {
				cfg, path, err := state.loadConfig()
				if err != nil {
					return err
				}
				cfg.BaseURL = c.BaseURL()
				cfg.Token = res.Token
				cfg.Email = email
				if err := config.SaveTo(path, cfg); err != nil {
					return err
				}
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), res)
			}
			w := cmd.OutOrStdout()
			_, _ = fmt.Fprintf(w, "%s %s\n", styleOK.Render("REGISTERED"), email)
			if res.Token != "" {
				_, _ = fmt.Fprintf(w, "  %s\n", formatKV("Token", res.Token))
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&email, "email", "", "User email address")
	cmd.Flags().StringVar(&name, "name", "", "Display name")
	cmd.Flags().BoolVar(&passwordStdin, "password-stdin", false, "Read password from stdin")
	cmd.Flags().BoolVar(&save, "save", true, "Save returned token to config file")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	return cmd
}

func newLoginCmd(state *appState) *cobra.Command {
	var (
		email         string
		name          string
		passwordStdin bool
		asJSON        bool
	)
	cmd := &cobra.Command{
		Use:   "login",
		Short: "Exchange email/password for a bearer API token and save it to config",
		RunE: func(cmd *cobra.Command, _ []string) error {
			if email == "" {
				return fmt.Errorf("--email is required")
			}
			password, err := readPassword(cmd, passwordStdin)
			if err != nil {
				return err
			}
			c, err := state.newClient()
			if err != nil {
				return err
			}
			res, err := c.CreateToken(cmd.Context(), client.CreateTokenRequest{
				Email:    email,
				Password: password,
				Name:     name,
			})
			if err != nil {
				return err
			}
			cfg, path, err := state.loadConfig()
			if err != nil {
				return err
			}
			cfg.BaseURL = c.BaseURL()
			cfg.Token = res.Token
			cfg.Email = email
			if err := config.SaveTo(path, cfg); err != nil {
				return err
			}
			if asJSON {
				return writeJSON(cmd.OutOrStdout(), res)
			}
			_, _ = fmt.Fprintf(cmd.OutOrStdout(), "%s saved token for %s to %s\n",
				styleOK.Render("LOGGED IN"),
				email,
				styleDim.Render(path),
			)
			return nil
		},
	}
	cmd.Flags().StringVar(&email, "email", "", "User email address")
	cmd.Flags().StringVar(&name, "name", "cli", "Token name")
	cmd.Flags().BoolVar(&passwordStdin, "password-stdin", false, "Read password from stdin")
	cmd.Flags().BoolVar(&asJSON, "json", false, "Output as JSON")
	return cmd
}

func newTokenCmd(state *appState) *cobra.Command {
	tokCmd := &cobra.Command{
		Use:   "token",
		Short: "Manage API bearer tokens (list, create, revoke)",
	}

	var listJSON bool
	listCmd := &cobra.Command{
		Use:   "list",
		Short: "List API tokens for the authenticated user",
		RunE: func(cmd *cobra.Command, _ []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			tokens, err := c.ListTokens(cmd.Context())
			if err != nil {
				return err
			}
			if listJSON {
				return writeJSON(cmd.OutOrStdout(), tokens)
			}
			w := cmd.OutOrStdout()
			if len(tokens) == 0 {
				_, _ = fmt.Fprintln(w, styleDim.Render("No tokens found."))
				return nil
			}
			for _, t := range tokens {
				_, _ = fmt.Fprintf(w, "%-16s  %-16s  %s\n",
					styleAccent.Render(t.ID),
					t.Name,
					styleDim.Render(t.CreatedAt),
				)
			}
			return nil
		},
	}
	listCmd.Flags().BoolVar(&listJSON, "json", false, "Output as JSON")

	var (
		createEmail         string
		createName          string
		createPasswordStdin bool
		createJSON          bool
	)
	createCmd := &cobra.Command{
		Use:   "create",
		Short: "Create a new API bearer token",
		RunE: func(cmd *cobra.Command, _ []string) error {
			if createEmail == "" {
				return fmt.Errorf("--email is required")
			}
			password, err := readPassword(cmd, createPasswordStdin)
			if err != nil {
				return err
			}
			c, err := state.newClient()
			if err != nil {
				return err
			}
			res, err := c.CreateToken(cmd.Context(), client.CreateTokenRequest{
				Email:    createEmail,
				Password: password,
				Name:     createName,
			})
			if err != nil {
				return err
			}
			if createJSON {
				return writeJSON(cmd.OutOrStdout(), res)
			}
			_, _ = fmt.Fprintln(cmd.OutOrStdout(), res.Token)
			return nil
		},
	}
	createCmd.Flags().StringVar(&createEmail, "email", "", "User email address")
	createCmd.Flags().StringVar(&createName, "name", "cli", "Token name")
	createCmd.Flags().BoolVar(&createPasswordStdin, "password-stdin", false, "Read password from stdin")
	createCmd.Flags().BoolVar(&createJSON, "json", false, "Output as JSON")

	revokeCmd := &cobra.Command{
		Use:   "revoke <token-id>",
		Short: "Revoke an API token by ID",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := state.newClient()
			if err != nil {
				return err
			}
			if err := c.RevokeToken(cmd.Context(), args[0]); err != nil {
				return err
			}
			_, _ = fmt.Fprintf(cmd.OutOrStdout(), "%s %s\n", styleOK.Render("REVOKED"), args[0])
			return nil
		},
	}

	tokCmd.AddCommand(listCmd, createCmd, revokeCmd)
	return tokCmd
}
