package commands

import (
	"fmt"
	"strings"

	"github.com/charmbracelet/lipgloss"
)

var (
	styleBrand   = lipgloss.NewStyle().Bold(true).Foreground(lipgloss.Color("#D99B43"))
	styleOK      = lipgloss.NewStyle().Bold(true).Foreground(lipgloss.Color("#8FA876"))
	styleErr     = lipgloss.NewStyle().Bold(true).Foreground(lipgloss.Color("#E06C75"))
	styleDim     = lipgloss.NewStyle().Foreground(lipgloss.Color("#8B95A7"))
	styleAccent  = lipgloss.NewStyle().Foreground(lipgloss.Color("#E8C486")).Bold(true)
	styleShared  = lipgloss.NewStyle().Foreground(lipgloss.Color("#8FA876")).Bold(true)
	stylePrivate = lipgloss.NewStyle().Foreground(lipgloss.Color("#C47A6C")).Bold(true)
)

func formatVisibility(vis string) string {
	if strings.EqualFold(vis, "shared") {
		return styleShared.Render("shared")
	}
	return stylePrivate.Render("private")
}

func formatKV(label, val string) string {
	return fmt.Sprintf("%s %s", styleAccent.Render(label+":"), val)
}
