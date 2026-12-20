package main

import (
	"fmt"
	"os"

	"github.com/phin-tech/alexandria/cli/internal/commands"
)

func main() {
	if err := commands.NewRootCmd().Execute(); err != nil {
		_, _ = fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
}
