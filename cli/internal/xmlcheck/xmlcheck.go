package xmlcheck

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"math"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"
	"unicode"
)

const (
	DefaultMaxBytes = 5 * 1024 * 1024 // 5 MiB
	DefaultMaxDepth = 32
	DefaultMaxNodes = 25000

	maxCollectedErrors = 100
)

// Options configures resource limits for XML validation.
type Options struct {
	MaxBytes int
	MaxDepth int
	MaxNodes int
}

// DefaultOptions returns the standard Alexandria v1 validation limits.
func DefaultOptions() Options {
	return Options{
		MaxBytes: DefaultMaxBytes,
		MaxDepth: DefaultMaxDepth,
		MaxNodes: DefaultMaxNodes,
	}
}

func (o Options) withDefaults() Options {
	if o.MaxBytes <= 0 {
		o.MaxBytes = DefaultMaxBytes
	}
	if o.MaxDepth <= 0 {
		o.MaxDepth = DefaultMaxDepth
	}
	if o.MaxNodes <= 0 {
		o.MaxNodes = DefaultMaxNodes
	}
	return o
}

// ValidationError describes a single schema or security violation.
type ValidationError struct {
	Path    string `json:"path"`
	Line    int    `json:"line,omitempty"`
	Code    string `json:"code,omitempty"`
	Message string `json:"message"`
}

// Summary provides metadata extracted from a validated document.
type Summary struct {
	Title     string   `json:"title,omitempty"`
	Subtitle  string   `json:"subtitle,omitempty"`
	Status    string   `json:"status,omitempty"`
	Lang      string   `json:"lang,omitempty"`
	Authors   []string `json:"authors,omitempty"`
	Tags      []string `json:"tags,omitempty"`
	Sections  int      `json:"sections"`
	NodeCount int      `json:"node_count"`
	IDs       []string `json:"ids,omitempty"`
	ByteSize  int      `json:"byte_size"`
}

// ValidationResult holds the outcome of validating a semantic XML document.
type ValidationResult struct {
	Valid   bool              `json:"valid"`
	Errors  []ValidationError `json:"errors,omitempty"`
	Summary Summary           `json:"summary"`
}

// Validate parses and validates data against Alexandria Document Schema v1.0
// using strict XXE-safe settings and default resource limits.
func Validate(data []byte) ValidationResult {
	return ValidateWithOptions(data, DefaultOptions())
}

// ValidateWithOptions parses and validates data with custom resource limits.
func ValidateWithOptions(data []byte, opts Options) ValidationResult {
	opts = opts.withDefaults()
	v := &validator{
		opts:    opts,
		seenIDs: make(map[string]string),
		result: ValidationResult{
			Summary: Summary{
				ByteSize: len(data),
			},
		},
	}

	if len(bytes.TrimSpace(data)) == 0 {
		v.addError("/", 1, "empty_document", "document is empty")
		return v.finish()
	}

	if len(data) > opts.MaxBytes {
		v.addError("/", 1, "max_bytes_exceeded", fmt.Sprintf("document size %d bytes exceeds limit of %d bytes", len(data), opts.MaxBytes))
		return v.finish()
	}

	if err := scanForbiddenDeclarations(data); err != nil {
		v.addError("/", err.line, err.code, err.message)
		return v.finish()
	}

	dec := xml.NewDecoder(bytes.NewReader(data))
	dec.Strict = true
	dec.Entity = map[string]string{}

	rootSeen := false

	for {
		if len(v.result.Errors) >= maxCollectedErrors {
			break
		}
		tok, err := dec.Token()
		if err != nil {
			if errors.Is(err, io.EOF) {
				break
			}
			v.addError(v.currentPath(), tokenLine(dec), "xml_syntax_error", err.Error())
			return v.finish()
		}

		switch t := tok.(type) {
		case xml.Directive:
			upper := strings.ToUpper(strings.TrimSpace(string(t)))
			if strings.HasPrefix(upper, "DOCTYPE") || strings.HasPrefix(upper, "ENTITY") ||
				strings.HasPrefix(upper, "ELEMENT") || strings.HasPrefix(upper, "ATTLIST") ||
				strings.HasPrefix(upper, "NOTATION") {
				v.addError(v.currentPath(), tokenLine(dec), "forbidden_declaration", "DTD, DOCTYPE, and ENTITY declarations are forbidden")
				return v.finish()
			}
			v.addError(v.currentPath(), tokenLine(dec), "forbidden_directive", "XML declarations/directives are forbidden")
			return v.finish()

		case xml.StartElement:
			line := tokenLine(dec)
			v.result.Summary.NodeCount++
			if v.result.Summary.NodeCount > opts.MaxNodes {
				v.addError(v.currentPath(), line, "max_nodes_exceeded", fmt.Sprintf("element count exceeds limit of %d", opts.MaxNodes))
				return v.finish()
			}
			if len(v.stack)+1 > opts.MaxDepth {
				v.addError(v.currentPath()+"/"+t.Name.Local, line, "max_depth_exceeded", fmt.Sprintf("nesting depth exceeds limit of %d", opts.MaxDepth))
				return v.finish()
			}

			if len(v.stack) == 0 {
				if rootSeen {
					v.addError("/"+t.Name.Local, line, "multiple_roots", "document must have a single root element")
					return v.finish()
				}
				rootSeen = true
				v.enterRoot(t, line)
			} else {
				v.enterChild(t, line)
			}

		case xml.EndElement:
			if len(v.stack) == 0 {
				v.addError("/", tokenLine(dec), "unexpected_close", fmt.Sprintf("unexpected closing tag </%s>", t.Name.Local))
				return v.finish()
			}
			v.leaveElement(tokenLine(dec))

		case xml.CharData:
			text := string(t)
			if len(v.stack) == 0 {
				if strings.TrimSpace(text) != "" {
					v.addError("/", tokenLine(dec), "unexpected_text", "unexpected character data outside root element")
				}
				continue
			}
			top := v.stack[len(v.stack)-1]
			top.text.WriteString(text)
			if strings.TrimSpace(text) != "" && !allowsText(top.kind) {
				v.addError(top.path, tokenLine(dec), "unexpected_text", fmt.Sprintf("<%s> must not contain direct text", top.name))
			}

		case xml.ProcInst:
			if t.Target != "xml" {
				v.addError(v.currentPath(), tokenLine(dec), "forbidden_pi", fmt.Sprintf("processing instruction <?%s?> is not allowed", t.Target))
			}
		}
	}

	if !rootSeen {
		v.addError("/", 1, "missing_root", "missing <document> root element")
	}

	return v.finish()
}

type scanErr struct {
	line    int
	code    string
	message string
}

// scanForbiddenDeclarations scans raw XML bytes for <!DOCTYPE, <!ENTITY,
// <!ELEMENT, <!ATTLIST, and <!NOTATION outside comments and CDATA sections.
// This rejects DTD/XXE payloads BEFORE the XML parser processes them.
func scanForbiddenDeclarations(data []byte) *scanErr {
	line := 1
	n := len(data)
	for i := 0; i < n; {
		if data[i] == 0 {
			return &scanErr{line: line, code: "invalid_byte", message: "document contains null byte"}
		}
		if data[i] == '\n' {
			line++
			i++
			continue
		}
		if data[i] != '<' {
			i++
			continue
		}
		// Comment: <!-- ... -->
		if bytes.HasPrefix(data[i:], []byte("<!--")) {
			i += 4
			closed := false
			for i < n {
				if data[i] == '\n' {
					line++
				}
				if bytes.HasPrefix(data[i:], []byte("-->")) {
					i += 3
					closed = true
					break
				}
				i++
			}
			if !closed {
				return &scanErr{line: line, code: "unclosed_comment", message: "unclosed XML comment"}
			}
			continue
		}
		// CDATA: <![CDATA[ ... ]]>
		if bytes.HasPrefix(data[i:], []byte("<![CDATA[")) {
			i += 9
			closed := false
			for i < n {
				if data[i] == '\n' {
					line++
				}
				if bytes.HasPrefix(data[i:], []byte("]]>")) {
					i += 3
					closed = true
					break
				}
				i++
			}
			if !closed {
				return &scanErr{line: line, code: "unclosed_cdata", message: "unclosed CDATA section"}
			}
			continue
		}
		// Processing instruction: <? ... ?>
		if i+1 < n && data[i+1] == '?' {
			i += 2
			for i < n {
				if data[i] == '\n' {
					line++
				}
				if bytes.HasPrefix(data[i:], []byte("?>")) {
					i += 2
					break
				}
				i++
			}
			continue
		}
		// Any other <!... declaration (DOCTYPE, ENTITY, etc.)
		if i+1 < n && data[i+1] == '!' {
			rest := data[i+2:]
			j := 0
			for j < len(rest) && (rest[j] == ' ' || rest[j] == '\t' || rest[j] == '\r' || rest[j] == '\n') {
				j++
			}
			kw := strings.ToUpper(string(rest[j:min(len(rest), j+12)]))
			switch {
			case strings.HasPrefix(kw, "DOCTYPE"):
				return &scanErr{line: line, code: "forbidden_doctype", message: "<!DOCTYPE> declarations are forbidden"}
			case strings.HasPrefix(kw, "ENTITY"):
				return &scanErr{line: line, code: "forbidden_entity", message: "<!ENTITY> declarations are forbidden"}
			default:
				return &scanErr{line: line, code: "forbidden_declaration", message: "DTD/markup declarations are forbidden"}
			}
		}
		i++
	}
	return nil
}

type elemKind int

const (
	kindUnknown elemKind = iota
	kindDocument
	kindMeta
	kindSection
	kindInline
	kindInlineTextOnly // inline-code, link, cite, inline term
	kindPlainTextOnly  // title, subtitle, heading, author, tag, status, created, updated, code, diagram, column, attribution, authors, url, year, note, table/chart caption, definition/term
	kindList
	kindComparison
	kindFigure
	kindTable
	kindColumns
	kindRow
	kindChart
	kindSeries
	kindPoint
	kindCallout
	kindDefinition
	kindQuote
	kindReferences
	kindReference
)

type frame struct {
	name      string
	path      string
	line      int
	kind      elemKind
	parent    elemKind
	childIdx  int
	counts    map[string]int
	lastOrder int
	text      strings.Builder
}

type validator struct {
	opts    Options
	stack   []*frame
	seenIDs map[string]string
	result  ValidationResult
}

func (v *validator) finish() ValidationResult {
	v.result.Valid = len(v.result.Errors) == 0
	return v.result
}

func (v *validator) addError(elemPath string, line int, code, msg string) {
	if len(v.result.Errors) >= maxCollectedErrors {
		return
	}
	v.result.Errors = append(v.result.Errors, ValidationError{
		Path:    elemPath,
		Line:    line,
		Code:    code,
		Message: msg,
	})
}

func (v *validator) currentPath() string {
	if len(v.stack) == 0 {
		return "/"
	}
	return v.stack[len(v.stack)-1].path
}

func tokenLine(dec *xml.Decoder) int {
	line, _ := dec.InputPos()
	return line
}

func (v *validator) pushFrame(name, elemPath string, line int, kind, parent elemKind) *frame {
	f := &frame{
		name:   name,
		path:   elemPath,
		line:   line,
		kind:   kind,
		parent: parent,
		counts: make(map[string]int),
	}
	v.stack = append(v.stack, f)
	return f
}

func (v *validator) recordID(id, elemPath string, line int) {
	if strings.TrimSpace(id) == "" {
		v.addError(elemPath, line, "invalid_id", "id attribute must not be empty")
		return
	}
	if prev, dup := v.seenIDs[id]; dup {
		v.addError(elemPath, line, "duplicate_id", fmt.Sprintf("duplicate id %q (already defined at %s)", id, prev))
		return
	}
	v.seenIDs[id] = elemPath
	v.result.Summary.IDs = append(v.result.Summary.IDs, id)
}

func (v *validator) attrsMap(el xml.StartElement, elemPath string, line int, allowed map[string]bool) map[string]string {
	out := make(map[string]string, len(el.Attr))
	for _, a := range el.Attr {
		key := a.Name.Local
		if a.Name.Space != "" {
			v.addError(elemPath, line, "unknown_attribute", fmt.Sprintf("namespaced attribute %s:%s is not allowed on <%s>", a.Name.Space, a.Name.Local, el.Name.Local))
			continue
		}
		if !allowed[key] {
			v.addError(elemPath, line, "unknown_attribute", fmt.Sprintf("attribute %q is not allowed on <%s>", key, el.Name.Local))
			continue
		}
		out[key] = a.Value
	}
	return out
}

func (v *validator) enterRoot(el xml.StartElement, line int) {
	elemPath := "/" + el.Name.Local
	if el.Name.Space != "" {
		v.addError(elemPath, line, "invalid_namespace", "document elements must not use an XML namespace")
	}
	if el.Name.Local != "document" {
		v.addError(elemPath, line, "invalid_root", fmt.Sprintf("root element must be <document>, got <%s>", el.Name.Local))
		v.pushFrame(el.Name.Local, elemPath, line, kindUnknown, kindUnknown)
		return
	}
	attrs := v.attrsMap(el, elemPath, line, map[string]bool{
		"version": true,
		"id":      true,
		"lang":    true,
	})
	ver, ok := attrs["version"]
	if !ok {
		v.addError(elemPath, line, "missing_attribute", `<document> requires attribute "version"`)
	} else if ver != "1.0" {
		v.addError(elemPath, line, "invalid_version", fmt.Sprintf("unsupported document version %q (expected \"1.0\")", ver))
	}
	if id, hasID := attrs["id"]; hasID {
		v.recordID(id, elemPath, line)
	}
	if lang, hasLang := attrs["lang"]; hasLang {
		v.result.Summary.Lang = lang
	}
	v.pushFrame("document", elemPath, line, kindDocument, kindUnknown)
}

func (v *validator) enterChild(el xml.StartElement, line int) {
	parent := v.stack[len(v.stack)-1]
	name := el.Name.Local
	parent.childIdx++
	elemPath := fmt.Sprintf("%s/%s[%d]", parent.path, name, parent.childIdx)

	if el.Name.Space != "" {
		v.addError(elemPath, line, "invalid_namespace", fmt.Sprintf("element %s:%s must not use an XML namespace", el.Name.Space, name))
	}

	parent.counts[name]++
	kind := kindUnknown

	switch parent.kind {
	case kindDocument:
		order := map[string]int{
			"title":      1,
			"subtitle":   2,
			"summary":    3,
			"meta":       4,
			"section":    5,
			"references": 6,
		}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <document>", name))
			break
		}
		if o < parent.lastOrder {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<%s> is out of order inside <document>", name))
		}
		parent.lastOrder = o
		switch name {
		case "title", "subtitle":
			if parent.counts[name] > 1 {
				v.addError(elemPath, line, "duplicate_element", fmt.Sprintf("<%s> may appear at most once in <document>", name))
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindPlainTextOnly
		case "summary":
			if parent.counts[name] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<summary> may appear at most once in <document>")
			}
			v.validateOptionalID(el, elemPath, line)
			kind = kindInline
		case "meta":
			if parent.counts[name] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<meta> may appear at most once in <document>")
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindMeta
		case "section":
			v.validateOptionalID(el, elemPath, line)
			v.result.Summary.Sections++
			kind = kindSection
		case "references":
			if parent.counts[name] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<references> may appear at most once in <document>")
			}
			v.validateOptionalID(el, elemPath, line)
			kind = kindReferences
		}

	case kindMeta:
		order := map[string]int{
			"author":  1,
			"tag":     2,
			"status":  3,
			"created": 4,
			"updated": 5,
		}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <meta>", name))
			break
		}
		if o < parent.lastOrder {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<%s> is out of order inside <meta>", name))
		}
		parent.lastOrder = o
		if (name == "status" || name == "created" || name == "updated") && parent.counts[name] > 1 {
			v.addError(elemPath, line, "duplicate_element", fmt.Sprintf("<%s> may appear at most once in <meta>", name))
		}
		v.attrsMap(el, elemPath, line, map[string]bool{})
		kind = kindPlainTextOnly

	case kindSection:
		if name == "heading" {
			if parent.childIdx != 1 {
				v.addError(elemPath, line, "invalid_order", "<heading> must be the first child of <section>")
			}
			if parent.counts["heading"] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<heading> may appear at most once in <section>")
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindPlainTextOnly
			break
		}
		if parent.counts["heading"] == 0 {
			v.addError(elemPath, line, "missing_element", "<section> must begin with <heading>")
		}
		kind = v.enterBlockChild(el, elemPath, line)

	case kindInline:
		switch name {
		case "strong", "em":
			v.validateOptionalID(el, elemPath, line)
			kind = kindInline
		case "inline-code":
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindInlineTextOnly
		case "link":
			attrs := v.attrsMap(el, elemPath, line, map[string]bool{"href": true, "title": true})
			href, ok := attrs["href"]
			if !ok || strings.TrimSpace(href) == "" {
				v.addError(elemPath, line, "missing_attribute", `<link> requires attribute "href"`)
			} else if !isSafeURL(href) {
				v.addError(elemPath, line, "unsafe_url", fmt.Sprintf("unsafe or disallowed link href %q (allowed: http://, https://, mailto:, #)", href))
			}
			kind = kindInlineTextOnly
		case "cite":
			attrs := v.attrsMap(el, elemPath, line, map[string]bool{"ref": true})
			if ref, ok := attrs["ref"]; !ok || strings.TrimSpace(ref) == "" {
				v.addError(elemPath, line, "missing_attribute", `<cite> requires attribute "ref"`)
			}
			kind = kindInlineTextOnly
		case "term":
			v.attrsMap(el, elemPath, line, map[string]bool{"ref": true})
			kind = kindInlineTextOnly
		default:
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <%s>", name, parent.name))
		}

	case kindList:
		if name != "item" {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <list> (expected <item>)", name))
			break
		}
		v.validateOptionalID(el, elemPath, line)
		kind = kindInline

	case kindComparison:
		order := map[string]int{"plain": 1, "technical": 2}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <comparison>", name))
			break
		}
		if o < parent.lastOrder || parent.counts[name] > 1 {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<comparison> requires <plain> followed by <technical>"))
		}
		parent.lastOrder = o
		v.validateOptionalID(el, elemPath, line)
		kind = kindInline

	case kindFigure:
		if name != "caption" && name != "diagram" {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <figure>", name))
			break
		}
		if parent.counts[name] > 1 {
			v.addError(elemPath, line, "duplicate_element", fmt.Sprintf("<%s> may appear at most once inside <figure>", name))
		}
		if name == "caption" {
			v.validateOptionalID(el, elemPath, line)
			kind = kindInline
		} else {
			attrs := v.attrsMap(el, elemPath, line, map[string]bool{"format": true})
			format, ok := attrs["format"]
			if !ok {
				v.addError(elemPath, line, "missing_attribute", `<diagram> requires attribute "format"`)
			} else if !oneOf(format, "ascii", "mermaid", "dot") {
				v.addError(elemPath, line, "invalid_enum", fmt.Sprintf("invalid diagram format %q (expected ascii, mermaid, or dot)", format))
			}
			kind = kindPlainTextOnly
		}

	case kindTable:
		order := map[string]int{"caption": 1, "columns": 2, "row": 3}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <table>", name))
			break
		}
		if o < parent.lastOrder {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<%s> is out of order inside <table>", name))
		}
		parent.lastOrder = o
		switch name {
		case "caption":
			if parent.counts[name] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<caption> may appear at most once in <table>")
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindPlainTextOnly
		case "columns":
			if parent.counts[name] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<columns> may appear at most once in <table>")
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindColumns
		case "row":
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindRow
		}

	case kindColumns:
		if name != "column" {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <columns> (expected <column>)", name))
			break
		}
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"align": true})
		if align, ok := attrs["align"]; ok && !oneOf(align, "left", "center", "right") {
			v.addError(elemPath, line, "invalid_enum", fmt.Sprintf("invalid column align %q (expected left, center, or right)", align))
		}
		kind = kindPlainTextOnly

	case kindRow:
		if name != "cell" {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <row> (expected <cell>)", name))
			break
		}
		v.validateOptionalID(el, elemPath, line)
		kind = kindInline

	case kindChart:
		order := map[string]int{"title": 1, "caption": 2, "series": 3}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <chart>", name))
			break
		}
		if o < parent.lastOrder {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<%s> is out of order inside <chart>", name))
		}
		parent.lastOrder = o
		switch name {
		case "title", "caption":
			if parent.counts[name] > 1 {
				v.addError(elemPath, line, "duplicate_element", fmt.Sprintf("<%s> may appear at most once in <chart>", name))
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindPlainTextOnly
		case "series":
			attrs := v.attrsMap(el, elemPath, line, map[string]bool{"name": true})
			if sname, ok := attrs["name"]; !ok || strings.TrimSpace(sname) == "" {
				v.addError(elemPath, line, "missing_attribute", `<series> requires attribute "name"`)
			}
			kind = kindSeries
		}

	case kindSeries:
		if name != "point" {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <series> (expected <point>)", name))
			break
		}
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"label": true, "value": true})
		if label, ok := attrs["label"]; !ok || strings.TrimSpace(label) == "" {
			v.addError(elemPath, line, "missing_attribute", `<point> requires attribute "label"`)
		}
		rawVal, ok := attrs["value"]
		if !ok || strings.TrimSpace(rawVal) == "" {
			v.addError(elemPath, line, "missing_attribute", `<point> requires attribute "value"`)
		} else {
			f, err := strconv.ParseFloat(strings.TrimSpace(rawVal), 64)
			if err != nil || math.IsNaN(f) || math.IsInf(f, 0) {
				v.addError(elemPath, line, "invalid_number", fmt.Sprintf("<point> value %q must be a finite number", rawVal))
			}
		}
		kind = kindPoint

	case kindCallout:
		order := map[string]int{"title": 1, "paragraph": 2}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <callout>", name))
			break
		}
		if o < parent.lastOrder {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<%s> is out of order inside <callout>", name))
		}
		parent.lastOrder = o
		if name == "title" {
			if parent.counts["title"] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<title> may appear at most once in <callout>")
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindPlainTextOnly
		} else {
			v.validateOptionalID(el, elemPath, line)
			kind = kindInline
		}

	case kindDefinition:
		order := map[string]int{"term": 1, "meaning": 2}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <definition>", name))
			break
		}
		if o < parent.lastOrder || parent.counts[name] > 1 {
			v.addError(elemPath, line, "invalid_order", "<definition> requires <term> followed by <meaning>")
		}
		parent.lastOrder = o
		if name == "term" {
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindPlainTextOnly
		} else {
			v.validateOptionalID(el, elemPath, line)
			kind = kindInline
		}

	case kindQuote:
		order := map[string]int{"paragraph": 1, "attribution": 2}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <quote>", name))
			break
		}
		if o < parent.lastOrder {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<%s> is out of order inside <quote>", name))
		}
		parent.lastOrder = o
		if name == "paragraph" {
			v.validateOptionalID(el, elemPath, line)
			kind = kindInline
		} else {
			if parent.counts["attribution"] > 1 {
				v.addError(elemPath, line, "duplicate_element", "<attribution> may appear at most once in <quote>")
			}
			v.attrsMap(el, elemPath, line, map[string]bool{})
			kind = kindPlainTextOnly
		}

	case kindReferences:
		if name != "reference" {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <references> (expected <reference>)", name))
			break
		}
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true})
		id, ok := attrs["id"]
		if !ok || strings.TrimSpace(id) == "" {
			v.addError(elemPath, line, "missing_attribute", `<reference> requires attribute "id"`)
		} else {
			v.recordID(id, elemPath, line)
		}
		kind = kindReference

	case kindReference:
		order := map[string]int{"title": 1, "authors": 2, "url": 3, "year": 4, "note": 5}
		o, ok := order[name]
		if !ok {
			v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <reference>", name))
			break
		}
		if o < parent.lastOrder || parent.counts[name] > 1 {
			v.addError(elemPath, line, "invalid_order", fmt.Sprintf("<%s> is out of order or duplicated inside <reference>", name))
		}
		parent.lastOrder = o
		v.attrsMap(el, elemPath, line, map[string]bool{})
		kind = kindPlainTextOnly

	case kindPlainTextOnly, kindInlineTextOnly, kindPoint:
		v.addError(elemPath, line, "invalid_element", fmt.Sprintf("child element <%s> is not allowed inside <%s>", name, parent.name))
	}

	v.pushFrame(name, elemPath, line, kind, parent.kind)
}

func (v *validator) enterBlockChild(el xml.StartElement, elemPath string, line int) elemKind {
	switch el.Name.Local {
	case "paragraph":
		v.validateOptionalID(el, elemPath, line)
		return kindInline
	case "list":
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true, "ordered": true})
		if id, ok := attrs["id"]; ok {
			v.recordID(id, elemPath, line)
		}
		if ord, ok := attrs["ordered"]; ok && !oneOf(ord, "true", "false", "1", "0") {
			v.addError(elemPath, line, "invalid_boolean", fmt.Sprintf("invalid boolean %q for ordered attribute", ord))
		}
		return kindList
	case "comparison":
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true, "label": true})
		if id, ok := attrs["id"]; ok {
			v.recordID(id, elemPath, line)
		}
		return kindComparison
	case "code":
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true, "language": true, "filename": true, "caption": true})
		if id, ok := attrs["id"]; ok {
			v.recordID(id, elemPath, line)
		}
		return kindPlainTextOnly
	case "figure":
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true, "src": true, "alt": true})
		if id, ok := attrs["id"]; ok {
			v.recordID(id, elemPath, line)
		}
		if alt, ok := attrs["alt"]; !ok || strings.TrimSpace(alt) == "" {
			v.addError(elemPath, line, "missing_attribute", `<figure> requires attribute "alt"`)
		}
		if src, ok := attrs["src"]; ok {
			if !isSafeAssetPath(src) {
				v.addError(elemPath, line, "unsafe_asset_path", fmt.Sprintf("unsafe figure src %q (must be a relative path without '..' or scheme)", src))
			}
		}
		return kindFigure
	case "table":
		v.validateOptionalID(el, elemPath, line)
		return kindTable
	case "chart":
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true, "type": true, "unit": true})
		if id, ok := attrs["id"]; ok {
			v.recordID(id, elemPath, line)
		}
		ct, ok := attrs["type"]
		if !ok {
			v.addError(elemPath, line, "missing_attribute", `<chart> requires attribute "type"`)
		} else if !oneOf(ct, "bar", "line") {
			v.addError(elemPath, line, "invalid_enum", fmt.Sprintf("invalid chart type %q (expected bar or line)", ct))
		}
		return kindChart
	case "callout":
		attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true, "kind": true})
		if id, ok := attrs["id"]; ok {
			v.recordID(id, elemPath, line)
		}
		ck, ok := attrs["kind"]
		if !ok {
			v.addError(elemPath, line, "missing_attribute", `<callout> requires attribute "kind"`)
		} else if !oneOf(ck, "note", "tip", "warning", "caution", "important") {
			v.addError(elemPath, line, "invalid_enum", fmt.Sprintf("invalid callout kind %q (expected note, tip, warning, caution, or important)", ck))
		}
		return kindCallout
	case "definition":
		v.validateOptionalID(el, elemPath, line)
		return kindDefinition
	case "quote":
		v.validateOptionalID(el, elemPath, line)
		return kindQuote
	case "section":
		v.validateOptionalID(el, elemPath, line)
		v.result.Summary.Sections++
		return kindSection
	default:
		v.addError(elemPath, line, "invalid_element", fmt.Sprintf("<%s> is not allowed inside <section>", el.Name.Local))
		return kindUnknown
	}
}

func (v *validator) validateOptionalID(el xml.StartElement, elemPath string, line int) {
	attrs := v.attrsMap(el, elemPath, line, map[string]bool{"id": true})
	if id, ok := attrs["id"]; ok {
		v.recordID(id, elemPath, line)
	}
}

func (v *validator) leaveElement(line int) {
	f := v.stack[len(v.stack)-1]
	v.stack = v.stack[:len(v.stack)-1]
	text := strings.TrimSpace(f.text.String())

	switch f.kind {
	case kindDocument:
		if f.counts["title"] == 0 {
			v.addError(f.path, line, "missing_element", "<document> requires <title>")
		}
		if f.counts["section"] == 0 {
			v.addError(f.path, line, "missing_element", "<document> requires at least one <section>")
		}

	case kindSection:
		if f.counts["heading"] == 0 {
			v.addError(f.path, line, "missing_element", "<section> requires <heading>")
		}

	case kindList:
		if f.counts["item"] == 0 {
			v.addError(f.path, line, "missing_element", "<list> requires at least one <item>")
		}

	case kindComparison:
		if f.counts["plain"] == 0 {
			v.addError(f.path, line, "missing_element", "<comparison> requires <plain>")
		}
		if f.counts["technical"] == 0 {
			v.addError(f.path, line, "missing_element", "<comparison> requires <technical>")
		}

	case kindTable:
		if f.counts["columns"] == 0 {
			v.addError(f.path, line, "missing_element", "<table> requires <columns>")
		}

	case kindColumns:
		if f.counts["column"] == 0 {
			v.addError(f.path, line, "missing_element", "<columns> requires at least one <column>")
		}

	case kindRow:
		if f.counts["cell"] == 0 {
			v.addError(f.path, line, "missing_element", "<row> requires at least one <cell>")
		}

	case kindChart:
		if f.counts["series"] == 0 {
			v.addError(f.path, line, "missing_element", "<chart> requires at least one <series>")
		}

	case kindSeries:
		if f.counts["point"] == 0 {
			v.addError(f.path, line, "missing_element", "<series> requires at least one <point>")
		}

	case kindCallout:
		if f.counts["paragraph"] == 0 {
			v.addError(f.path, line, "missing_element", "<callout> requires at least one <paragraph>")
		}

	case kindDefinition:
		if f.counts["term"] == 0 {
			v.addError(f.path, line, "missing_element", "<definition> requires <term>")
		}
		if f.counts["meaning"] == 0 {
			v.addError(f.path, line, "missing_element", "<definition> requires <meaning>")
		}

	case kindQuote:
		if f.counts["paragraph"] == 0 {
			v.addError(f.path, line, "missing_element", "<quote> requires at least one <paragraph>")
		}

	case kindReferences:
		if f.counts["reference"] == 0 {
			v.addError(f.path, line, "missing_element", "<references> requires at least one <reference>")
		}

	case kindReference:
		if f.counts["title"] == 0 {
			v.addError(f.path, line, "missing_element", "<reference> requires <title>")
		}

	case kindPlainTextOnly:
		switch {
		case f.name == "title" && f.parent == kindDocument:
			if text == "" {
				v.addError(f.path, f.line, "empty_element", "<title> must not be empty")
			}
			v.result.Summary.Title = text
		case f.name == "subtitle" && f.parent == kindDocument:
			v.result.Summary.Subtitle = text
		case f.name == "heading" && f.parent == kindSection:
			if text == "" {
				v.addError(f.path, f.line, "empty_element", "<heading> must not be empty")
			}
		case f.name == "author" && f.parent == kindMeta:
			if text != "" {
				v.result.Summary.Authors = append(v.result.Summary.Authors, text)
			}
		case f.name == "tag" && f.parent == kindMeta:
			if text != "" {
				v.result.Summary.Tags = append(v.result.Summary.Tags, text)
			}
		case f.name == "status" && f.parent == kindMeta:
			if !oneOf(text, "draft", "review", "published", "archived") {
				v.addError(f.path, f.line, "invalid_enum", fmt.Sprintf("invalid status %q (expected draft, review, published, or archived)", text))
			} else {
				v.result.Summary.Status = text
			}
		case (f.name == "created" || f.name == "updated") && f.parent == kindMeta:
			if !isValidDateTime(text) {
				v.addError(f.path, f.line, "invalid_datetime", fmt.Sprintf("invalid dateTime %q for <%s> (expected RFC3339)", text, f.name))
			}
		case f.name == "url" && f.parent == kindReference:
			if text != "" && !isSafeURL(text) {
				v.addError(f.path, f.line, "unsafe_url", fmt.Sprintf("unsafe or disallowed reference url %q (allowed: http://, https://, mailto:, #)", text))
			}
		}
	}
}

func allowsText(k elemKind) bool {
	switch k {
	case kindInline, kindInlineTextOnly, kindPlainTextOnly, kindUnknown:
		return true
	default:
		return false
	}
}

func oneOf(val string, allowed ...string) bool {
	for _, a := range allowed {
		if val == a {
			return true
		}
	}
	return false
}

func isValidDateTime(s string) bool {
	if _, err := time.Parse(time.RFC3339, s); err == nil {
		return true
	}
	if _, err := time.Parse(time.RFC3339Nano, s); err == nil {
		return true
	}
	return false
}

func isSafeURL(raw string) bool {
	s := strings.TrimSpace(raw)
	if s == "" {
		return false
	}
	for _, r := range s {
		if unicode.IsControl(r) {
			return false
		}
	}
	if strings.HasPrefix(s, "#") {
		return true
	}
	// Disallow protocol-relative URLs like //evil.example
	if strings.HasPrefix(s, "//") {
		return false
	}
	u, err := url.Parse(s)
	if err != nil {
		return false
	}
	switch strings.ToLower(u.Scheme) {
	case "http", "https":
		return u.Host != ""
	case "mailto":
		return u.Opaque != "" || u.Host != ""
	default:
		return false
	}
}

func isSafeAssetPath(raw string) bool {
	s := strings.TrimSpace(raw)
	if s == "" || s == "." {
		return false
	}
	if strings.ContainsAny(s, "\\\x00") {
		return false
	}
	for _, r := range s {
		if unicode.IsControl(r) {
			return false
		}
	}
	if strings.HasPrefix(s, "/") {
		return false
	}
	if strings.Contains(s, ":") {
		return false
	}
	for _, seg := range strings.Split(s, "/") {
		if seg == ".." {
			return false
		}
	}
	cleaned := path.Clean(s)
	if cleaned == "." || cleaned == ".." || strings.HasPrefix(cleaned, "../") || strings.HasPrefix(cleaned, "/") {
		return false
	}
	return true
}
