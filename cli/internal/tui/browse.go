package tui

import (
	"bytes"
	"context"
	"encoding/xml"
	"fmt"
	"io"
	"strconv"
	"strings"
	"time"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/lipgloss"

	"github.com/phin-tech/alexandria/cli/internal/client"
)

// Warm amber & slate editorial palette.
var (
	colorAmber     = lipgloss.Color("#D99B43")
	colorAmberSoft = lipgloss.Color("#E8C486")
	colorIvory     = lipgloss.Color("#ECEFF4")
	colorSlate     = lipgloss.Color("#262B35")
	colorSlateAlt  = lipgloss.Color("#323946")
	colorBorder    = lipgloss.Color("#464F60")
	colorMuted     = lipgloss.Color("#8B95A7")
	colorShared    = lipgloss.Color("#8FA876")
	colorPrivate   = lipgloss.Color("#C47A6C")
	colorError     = lipgloss.Color("#E06C75")

	styleHeader = lipgloss.NewStyle().
			Bold(true).
			Foreground(colorSlate).
			Background(colorAmber).
			Padding(0, 1)

	styleHeaderMeta = lipgloss.NewStyle().
			Foreground(colorMuted).
			Padding(0, 1)

	stylePane = lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(colorBorder).
			Padding(0, 1)

	stylePaneFocused = lipgloss.NewStyle().
				Border(lipgloss.RoundedBorder()).
				BorderForeground(colorAmber).
				Padding(0, 1)

	stylePaneTitle = lipgloss.NewStyle().
			Bold(true).
			Foreground(colorAmberSoft)

	styleSelectedRow = lipgloss.NewStyle().
				Background(colorSlateAlt).
				Foreground(colorIvory).
				Bold(true).
				Padding(0, 1)

	styleRow = lipgloss.NewStyle().
			Foreground(colorIvory).
			Padding(0, 1)

	styleMuted = lipgloss.NewStyle().
			Foreground(colorMuted)

	styleLabel = lipgloss.NewStyle().
			Foreground(colorAmberSoft).
			Bold(true)

	styleBadgeShared = lipgloss.NewStyle().
				Foreground(colorSlate).
				Background(colorShared).
				Bold(true).
				Padding(0, 1)

	styleBadgePrivate = lipgloss.NewStyle().
				Foreground(colorIvory).
				Background(colorPrivate).
				Bold(true).
				Padding(0, 1)

	styleTag = lipgloss.NewStyle().
			Foreground(colorAmberSoft).
			Background(colorSlateAlt).
			Padding(0, 1)

	styleFooter = lipgloss.NewStyle().
			Foreground(colorMuted).
			Padding(0, 1)

	styleKey = lipgloss.NewStyle().
			Foreground(colorAmber).
			Bold(true)

	styleError = lipgloss.NewStyle().
			Foreground(colorError).
			Bold(true)
)

type detailMode int

const (
	modeMeta detailMode = iota
	modeOutline
	modeSource
)

type outlineItem struct {
	Depth   int
	Heading string
	ID      string
}

type docsLoadedMsg struct {
	docs []client.Document
	err  error
}

type versionsLoadedMsg struct {
	docID    string
	versions []client.Version
	err      error
}

type sourceLoadedMsg struct {
	docID   string
	version string
	source  string
	err     error
}

// Model is the Bubble Tea state for `alexandria browse`.
type Model struct {
	client *client.Client
	width  int
	height int

	docs     []client.Document
	filtered []client.Document
	cursor   int

	filtering bool
	filter    string

	loading   bool
	statusMsg string
	errMsg    string

	mode detailMode

	versionsCache map[string][]client.Version
	versionIdx    map[string]int
	sourceCache   map[string]string
	sourceScroll  int
}

// NewBrowseModel creates the initial Bubble Tea model for browsing documents.
func NewBrowseModel(c *client.Client) Model {
	return Model{
		client:        c,
		loading:       true,
		versionsCache: make(map[string][]client.Version),
		versionIdx:    make(map[string]int),
		sourceCache:   make(map[string]string),
	}
}

// Run launches the interactive Bubble Tea document browser.
func Run(c *client.Client) error {
	p := tea.NewProgram(NewBrowseModel(c), tea.WithAltScreen())
	_, err := p.Run()
	return err
}

func (m Model) Init() tea.Cmd {
	return m.fetchDocsCmd()
}

func (m Model) fetchDocsCmd() tea.Cmd {
	return func() tea.Msg {
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		docs, err := m.client.ListDocuments(ctx, client.ListDocumentsOptions{})
		return docsLoadedMsg{docs: docs, err: err}
	}
}

func (m Model) fetchVersionsCmd(docID string) tea.Cmd {
	return func() tea.Msg {
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		versions, err := m.client.ListVersions(ctx, docID)
		return versionsLoadedMsg{docID: docID, versions: versions, err: err}
	}
}

func (m Model) fetchSourceCmd(docID, version string) tea.Cmd {
	return func() tea.Msg {
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		src, err := m.client.GetSource(ctx, docID, version)
		return sourceLoadedMsg{docID: docID, version: version, source: src, err: err}
	}
}

func (m Model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width = msg.Width
		m.height = msg.Height
		return m, nil

	case docsLoadedMsg:
		m.loading = false
		if msg.err != nil {
			m.errMsg = msg.err.Error()
			return m, nil
		}
		m.errMsg = ""
		m.docs = msg.docs
		m.applyFilter()
		m.statusMsg = fmt.Sprintf("Loaded %d document(s)", len(m.docs))
		if doc := m.selectedDoc(); doc != nil {
			if _, ok := m.versionsCache[doc.ID]; !ok {
				return m, m.fetchVersionsCmd(doc.ID)
			}
		}
		return m, nil

	case versionsLoadedMsg:
		if msg.err != nil {
			m.errMsg = msg.err.Error()
			return m, nil
		}
		m.versionsCache[msg.docID] = msg.versions
		if _, ok := m.versionIdx[msg.docID]; !ok {
			m.versionIdx[msg.docID] = 0
		}
		return m, nil

	case sourceLoadedMsg:
		if msg.err != nil {
			m.errMsg = msg.err.Error()
			return m, nil
		}
		m.errMsg = ""
		m.sourceCache[sourceKey(msg.docID, msg.version)] = msg.source
		return m, nil

	case tea.KeyMsg:
		if m.filtering {
			return m.handleFilterKey(msg)
		}
		return m.handleNormalKey(msg)
	}
	return m, nil
}

func (m Model) handleFilterKey(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.Type {
	case tea.KeyEsc:
		m.filtering = false
		m.filter = ""
		m.applyFilter()
		return m, nil
	case tea.KeyEnter:
		m.filtering = false
		m.applyFilter()
		return m, m.ensureSelectedVersions()
	case tea.KeyBackspace, tea.KeyDelete:
		runes := []rune(m.filter)
		if len(runes) > 0 {
			m.filter = string(runes[:len(runes)-1])
			m.applyFilter()
		}
		return m, nil
	case tea.KeyRunes:
		m.filter += string(msg.Runes)
		m.applyFilter()
		return m, nil
	case tea.KeySpace:
		m.filter += " "
		m.applyFilter()
		return m, nil
	case tea.KeyCtrlC:
		return m, tea.Quit
	}
	return m, nil
}

func (m Model) handleNormalKey(msg tea.KeyMsg) (tea.Model, tea.Cmd) {
	switch msg.String() {
	case "q", "ctrl+c":
		return m, tea.Quit
	case "/":
		m.filtering = true
		return m, nil
	case "esc":
		if m.mode != modeMeta {
			m.mode = modeMeta
			m.sourceScroll = 0
			return m, nil
		}
		if m.filter != "" {
			m.filter = ""
			m.applyFilter()
		}
		return m, nil
	case "j", "down":
		if m.mode == modeSource {
			m.sourceScroll += 2
			return m, nil
		}
		if m.cursor < len(m.filtered)-1 {
			m.cursor++
			m.sourceScroll = 0
			return m, m.ensureSelectedVersions()
		}
		return m, nil
	case "k", "up":
		if m.mode == modeSource && m.sourceScroll > 0 {
			m.sourceScroll -= 2
			if m.sourceScroll < 0 {
				m.sourceScroll = 0
			}
			return m, nil
		}
		if m.cursor > 0 {
			m.cursor--
			m.sourceScroll = 0
			return m, m.ensureSelectedVersions()
		}
		return m, nil
	case "r":
		m.loading = true
		m.errMsg = ""
		m.versionsCache = make(map[string][]client.Version)
		m.sourceCache = make(map[string]string)
		m.sourceScroll = 0
		return m, m.fetchDocsCmd()
	case "enter":
		doc := m.selectedDoc()
		if doc == nil {
			return m, nil
		}
		if m.mode == modeOutline {
			m.mode = modeMeta
			return m, nil
		}
		m.mode = modeOutline
		ver := m.selectedVersionString(doc)
		if _, ok := m.sourceCache[sourceKey(doc.ID, ver)]; !ok {
			m.statusMsg = fmt.Sprintf("Loading outline for %s v%s...", doc.ID, ver)
			return m, m.fetchSourceCmd(doc.ID, ver)
		}
		return m, nil
	case "s":
		doc := m.selectedDoc()
		if doc == nil {
			return m, nil
		}
		if m.mode == modeSource {
			m.mode = modeMeta
			m.sourceScroll = 0
			return m, nil
		}
		m.mode = modeSource
		m.sourceScroll = 0
		ver := m.selectedVersionString(doc)
		if _, ok := m.sourceCache[sourceKey(doc.ID, ver)]; !ok {
			m.statusMsg = fmt.Sprintf("Loading source for %s v%s...", doc.ID, ver)
			return m, m.fetchSourceCmd(doc.ID, ver)
		}
		return m, nil
	case "v":
		doc := m.selectedDoc()
		if doc == nil {
			return m, nil
		}
		vers, ok := m.versionsCache[doc.ID]
		if !ok || len(vers) == 0 {
			return m, m.fetchVersionsCmd(doc.ID)
		}
		next := (m.versionIdx[doc.ID] + 1) % len(vers)
		m.versionIdx[doc.ID] = next
		m.sourceScroll = 0
		ver := strconv.Itoa(vers[next].Version)
		m.statusMsg = fmt.Sprintf("Selected version v%s", ver)
		if m.mode == modeSource || m.mode == modeOutline {
			if _, ok := m.sourceCache[sourceKey(doc.ID, ver)]; !ok {
				return m, m.fetchSourceCmd(doc.ID, ver)
			}
		}
		return m, nil
	}
	return m, nil
}

func (m *Model) ensureSelectedVersions() tea.Cmd {
	doc := m.selectedDoc()
	if doc == nil {
		return nil
	}
	var cmds []tea.Cmd
	if _, ok := m.versionsCache[doc.ID]; !ok {
		cmds = append(cmds, m.fetchVersionsCmd(doc.ID))
	}
	if m.mode == modeSource || m.mode == modeOutline {
		ver := m.selectedVersionString(doc)
		if _, ok := m.sourceCache[sourceKey(doc.ID, ver)]; !ok {
			cmds = append(cmds, m.fetchSourceCmd(doc.ID, ver))
		}
	}
	return tea.Batch(cmds...)
}

func (m *Model) applyFilter() {
	q := strings.ToLower(strings.TrimSpace(m.filter))
	if q == "" {
		m.filtered = append([]client.Document(nil), m.docs...)
	} else {
		var out []client.Document
		for _, d := range m.docs {
			if matchesFilter(d, q) {
				out = append(out, d)
			}
		}
		m.filtered = out
	}
	if m.cursor >= len(m.filtered) {
		m.cursor = max(0, len(m.filtered)-1)
	}
}

func matchesFilter(d client.Document, q string) bool {
	if strings.Contains(strings.ToLower(d.Title), q) ||
		strings.Contains(strings.ToLower(d.ID), q) ||
		strings.Contains(strings.ToLower(d.Slug), q) ||
		strings.Contains(strings.ToLower(d.Summary), q) ||
		strings.Contains(strings.ToLower(d.Visibility), q) {
		return true
	}
	for _, t := range d.Tags {
		if strings.Contains(strings.ToLower(t), q) {
			return true
		}
	}
	return false
}

func (m Model) selectedDoc() *client.Document {
	if m.cursor < 0 || m.cursor >= len(m.filtered) {
		return nil
	}
	return &m.filtered[m.cursor]
}

func (m Model) selectedVersionString(doc *client.Document) string {
	if vers, ok := m.versionsCache[doc.ID]; ok && len(vers) > 0 {
		idx := m.versionIdx[doc.ID]
		if idx >= 0 && idx < len(vers) {
			return strconv.Itoa(vers[idx].Version)
		}
	}
	if v := doc.EffectiveVersion(); v > 0 {
		return strconv.Itoa(v)
	}
	return "latest"
}

func sourceKey(docID, version string) string {
	return docID + "@" + version
}

func (m Model) View() string {
	width := m.width
	height := m.height
	if width <= 0 {
		width = 100
	}
	if height <= 0 {
		height = 28
	}

	header := m.renderHeader(width)
	footer := m.renderFooter(width)

	bodyHeight := max(8, height-4)
	if m.errMsg != "" {
		bodyHeight = max(6, bodyHeight-1)
	}

	var body string
	if width < 78 {
		leftH := max(5, bodyHeight/2)
		rightH := max(5, bodyHeight-leftH)
		body = lipgloss.JoinVertical(
			lipgloss.Left,
			m.renderListPane(width-2, leftH-2),
			m.renderDetailPane(width-2, rightH-2),
		)
	} else {
		leftW := min(48, max(32, width*42/100))
		rightW := width - leftW - 4
		body = lipgloss.JoinHorizontal(
			lipgloss.Top,
			m.renderListPane(leftW-2, bodyHeight-2),
			"  ",
			m.renderDetailPane(rightW-2, bodyHeight-2),
		)
	}

	parts := []string{header}
	if m.errMsg != "" {
		parts = append(parts, styleError.Render("  error: "+m.errMsg))
	}
	parts = append(parts, body, footer)
	return lipgloss.JoinVertical(lipgloss.Left, parts...)
}

func (m Model) renderHeader(width int) string {
	left := styleHeader.Render("ALEXANDRIA")
	urlInfo := styleHeaderMeta.Render(m.client.BaseURL())
	count := styleHeaderMeta.Render(fmt.Sprintf("%d/%d docs", len(m.filtered), len(m.docs)))
	status := ""
	if m.loading {
		status = styleHeaderMeta.Render("loading...")
	} else if m.statusMsg != "" {
		status = styleHeaderMeta.Render(m.statusMsg)
	}
	line := lipgloss.JoinHorizontal(lipgloss.Left, left, urlInfo, count, status)
	return lipgloss.NewStyle().Width(width).Render(line)
}

func (m Model) renderListPane(innerW, innerH int) string {
	var b strings.Builder
	title := stylePaneTitle.Render("DOCUMENTS")
	if m.filtering {
		title += "  " + styleKey.Render("/"+m.filter+"▌")
	} else if m.filter != "" {
		title += "  " + styleMuted.Render("filter: "+m.filter)
	}
	b.WriteString(title + "\n\n")

	if m.loading && len(m.docs) == 0 {
		b.WriteString(styleMuted.Render("Fetching documents..."))
	} else if len(m.filtered) == 0 {
		b.WriteString(styleMuted.Render("No matching documents."))
	} else {
		rowHeight := 3
		maxVisible := max(1, (innerH-2)/rowHeight)
		start := 0
		if m.cursor >= maxVisible {
			start = m.cursor - maxVisible + 1
		}
		end := min(len(m.filtered), start+maxVisible)

		for i := start; i < end; i++ {
			d := m.filtered[i]
			b.WriteString(m.renderDocRow(d, i == m.cursor, innerW))
			if i < end-1 {
				b.WriteString("\n")
			}
		}
	}

	paneStyle := stylePane
	if m.mode == modeMeta || m.filtering {
		paneStyle = stylePaneFocused
	}
	return paneStyle.Width(innerW).Height(innerH).Render(b.String())
}

func (m Model) renderDocRow(d client.Document, selected bool, width int) string {
	title := d.Title
	if title == "" {
		title = d.ID
	}
	ver := fmt.Sprintf("v%d", max(1, d.EffectiveVersion()))
	if d.EffectiveVersion() == 0 {
		ver = "v-"
	}
	badge := renderBadge(d.Visibility)
	titleBudget := max(10, width-18)
	title = truncate(title, titleBudget)

	line1 := fmt.Sprintf("%s  %s %s", badge, title, styleMuted.Render(ver))
	metaParts := []string{}
	if len(d.Tags) > 0 {
		metaParts = append(metaParts, "#"+strings.Join(d.Tags, " #"))
	}
	if ts := formatShortTime(d.EffectiveUpdated()); ts != "" {
		metaParts = append(metaParts, ts)
	}
	line2 := styleMuted.Render(truncate(strings.Join(metaParts, "  ·  "), max(10, width-4)))

	rowText := line1 + "\n" + line2
	if selected {
		return styleSelectedRow.Width(max(12, width-2)).Render(rowText)
	}
	return styleRow.Width(max(12, width-2)).Render(rowText)
}

func (m Model) renderDetailPane(innerW, innerH int) string {
	doc := m.selectedDoc()
	var b strings.Builder

	if doc == nil {
		b.WriteString(stylePaneTitle.Render("DETAILS") + "\n\n")
		b.WriteString(styleMuted.Render("Select a document to inspect metadata, versions, outline, and source XML."))
		return stylePane.Width(innerW).Height(innerH).Render(b.String())
	}

	verStr := m.selectedVersionString(doc)
	modeTag := "META"
	if m.mode == modeOutline {
		modeTag = "OUTLINE"
	} else if m.mode == modeSource {
		modeTag = "SOURCE XML"
	}
	b.WriteString(stylePaneTitle.Render(modeTag) + "  " + styleMuted.Render(doc.ID+" @ v"+verStr) + "\n\n")

	switch m.mode {
	case modeOutline:
		src, ok := m.sourceCache[sourceKey(doc.ID, verStr)]
		if !ok {
			b.WriteString(styleMuted.Render("Loading section outline..."))
		} else {
			items := extractOutline(src)
			if len(items) == 0 {
				b.WriteString(styleMuted.Render("No sections found in source XML."))
			} else {
				for _, item := range items {
					indent := strings.Repeat("  ", item.Depth)
					idSuffix := ""
					if item.ID != "" {
						idSuffix = " " + styleMuted.Render("#"+item.ID)
					}
					b.WriteString(fmt.Sprintf("%s• %s%s\n", indent, item.Heading, idSuffix))
				}
			}
		}

	case modeSource:
		src, ok := m.sourceCache[sourceKey(doc.ID, verStr)]
		if !ok {
			b.WriteString(styleMuted.Render("Loading source XML..."))
		} else {
			lines := strings.Split(src, "\n")
			maxLines := max(4, innerH-4)
			start := min(m.sourceScroll, max(0, len(lines)-1))
			end := min(len(lines), start+maxLines)
			for i := start; i < end; i++ {
				num := styleMuted.Render(fmt.Sprintf("%4d ", i+1))
				b.WriteString(num + truncate(lines[i], max(10, innerW-7)) + "\n")
			}
			if len(lines) > maxLines {
				b.WriteString(styleMuted.Render(fmt.Sprintf("\nlines %d-%d of %d (j/k to scroll)", start+1, end, len(lines))))
			}
		}

	default:
		title := doc.Title
		if title == "" {
			title = doc.ID
		}
		b.WriteString(lipgloss.NewStyle().Bold(true).Foreground(colorIvory).Render(title) + "\n")
		if doc.Subtitle != "" {
			b.WriteString(styleMuted.Render(doc.Subtitle) + "\n")
		}
		b.WriteString("\n")
		b.WriteString(renderBadge(doc.Visibility) + "  " + styleMuted.Render("ID: "+doc.ID))
		if doc.Slug != "" {
			b.WriteString("  " + styleMuted.Render("slug: "+doc.Slug))
		}
		b.WriteString("\n")
		if len(doc.Tags) > 0 {
			var tags []string
			for _, t := range doc.Tags {
				tags = append(tags, styleTag.Render("#"+t))
			}
			b.WriteString("\n" + strings.Join(tags, " ") + "\n")
		}
		if doc.Summary != "" {
			b.WriteString("\n" + styleLabel.Render("Summary") + "\n")
			b.WriteString(wrapText(doc.Summary, max(20, innerW-2)) + "\n")
		}
		b.WriteString("\n" + styleLabel.Render("Versions") + "\n")
		vers := m.versionsCache[doc.ID]
		if len(vers) == 0 {
			b.WriteString(styleMuted.Render(fmt.Sprintf("  v%s (press v to refresh/cycle)", verStr)) + "\n")
		} else {
			curIdx := m.versionIdx[doc.ID]
			for i, v := range vers {
				marker := "  "
				if i == curIdx {
					marker = styleKey.Render("▸ ")
				}
				ts := formatShortTime(v.EffectiveTimestamp())
				line := fmt.Sprintf("%sv%d", marker, v.Version)
				if v.Status != "" {
					line += "  " + styleMuted.Render("["+v.Status+"]")
				}
				if ts != "" {
					line += "  " + styleMuted.Render(ts)
				}
				if v.SourceHash != "" {
					line += "  " + styleMuted.Render(truncate(v.SourceHash, 12))
				}
				b.WriteString(line + "\n")
			}
		}
	}

	paneStyle := stylePane
	if m.mode != modeMeta && !m.filtering {
		paneStyle = stylePaneFocused
	}
	return paneStyle.Width(innerW).Height(innerH).Render(b.String())
}

func (m Model) renderFooter(width int) string {
	keys := []string{
		styleKey.Render("j/k") + " move/scroll",
		styleKey.Render("/") + " filter",
		styleKey.Render("enter") + " outline",
		styleKey.Render("v") + " cycle version",
		styleKey.Render("s") + " source",
		styleKey.Render("r") + " refresh",
		styleKey.Render("q") + " quit",
	}
	return styleFooter.Width(width).Render(strings.Join(keys, "  ·  "))
}

func renderBadge(vis string) string {
	if strings.EqualFold(vis, "shared") {
		return styleBadgeShared.Render("SHARED")
	}
	return styleBadgePrivate.Render("PRIVATE")
}

func formatShortTime(ts string) string {
	if ts == "" {
		return ""
	}
	for _, layout := range []string{time.RFC3339Nano, time.RFC3339} {
		if t, err := time.Parse(layout, ts); err == nil {
			return t.Local().Format("2006-01-02 15:04")
		}
	}
	if len(ts) >= 16 {
		return ts[:16]
	}
	return ts
}

func truncate(s string, maxLen int) string {
	if maxLen <= 0 {
		return ""
	}
	r := []rune(s)
	if len(r) <= maxLen {
		return s
	}
	if maxLen <= 1 {
		return "…"
	}
	return string(r[:maxLen-1]) + "…"
}

func wrapText(s string, width int) string {
	words := strings.Fields(s)
	if len(words) == 0 || width <= 0 {
		return s
	}
	var lines []string
	cur := words[0]
	for _, w := range words[1:] {
		if len([]rune(cur))+1+len([]rune(w)) > width {
			lines = append(lines, cur)
			cur = w
		} else {
			cur += " " + w
		}
	}
	lines = append(lines, cur)
	return strings.Join(lines, "\n")
}

func extractOutline(xmlSrc string) []outlineItem {
	dec := xml.NewDecoder(bytes.NewReader([]byte(xmlSrc)))
	dec.Strict = true
	dec.Entity = map[string]string{}

	type secState struct {
		depth   int
		id      string
		heading strings.Builder
	}
	var stack []*secState
	inHeading := false
	var items []outlineItem

	for {
		tok, err := dec.Token()
		if err != nil {
			if err == io.EOF {
				break
			}
			break
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "section":
				var id string
				for _, a := range t.Attr {
					if a.Name.Local == "id" {
						id = a.Value
					}
				}
				stack = append(stack, &secState{depth: len(stack), id: id})
			case "heading":
				if len(stack) > 0 {
					inHeading = true
				}
			}
		case xml.CharData:
			if inHeading && len(stack) > 0 {
				stack[len(stack)-1].heading.Write(t)
			}
		case xml.EndElement:
			switch t.Name.Local {
			case "heading":
				if inHeading && len(stack) > 0 {
					top := stack[len(stack)-1]
					items = append(items, outlineItem{
						Depth:   top.depth,
						Heading: strings.TrimSpace(top.heading.String()),
						ID:      top.id,
					})
					inHeading = false
				}
			case "section":
				if len(stack) > 0 {
					stack = stack[:len(stack)-1]
				}
			}
		}
	}
	return items
}
