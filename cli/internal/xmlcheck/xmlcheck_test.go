package xmlcheck

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestValidateIstioMigrationExample(t *testing.T) {
	path := filepath.Join("..", "..", "..", "spec", "examples", "istio-migration.xml")
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read example XML: %v", err)
	}
	res := Validate(data)
	if !res.Valid {
		t.Fatalf("expected example XML to be valid, got errors: %+v", res.Errors)
	}
	if res.Summary.Title != "Istio Migration Proposal" {
		t.Errorf("unexpected title: %q", res.Summary.Title)
	}
	if res.Summary.Sections != 3 {
		t.Errorf("expected 3 sections, got %d", res.Summary.Sections)
	}
	if res.Summary.Status != "review" {
		t.Errorf("expected status review, got %q", res.Summary.Status)
	}
	if len(res.Summary.Tags) != 3 {
		t.Errorf("expected 3 tags, got %v", res.Summary.Tags)
	}
	if res.Summary.NodeCount < 30 {
		t.Errorf("expected substantial node count, got %d", res.Summary.NodeCount)
	}
	if len(res.Summary.IDs) == 0 {
		t.Errorf("expected collected IDs")
	}
}

func TestRejectsXXEAndDoctype(t *testing.T) {
	cases := []struct {
		name string
		xml  string
	}{
		{
			name: "classic XXE",
			xml: `<?xml version="1.0"?>
<!DOCTYPE document [
  <!ENTITY xxe SYSTEM "file:///etc/passwd">
]>
<document version="1.0"><title>&xxe;</title><section><heading>H</heading></section></document>`,
		},
		{
			name: "lowercase doctype",
			xml:  `<!doctype document SYSTEM "http://evil.example/a.dtd"><document version="1.0"><title>T</title><section><heading>H</heading></section></document>`,
		},
		{
			name: "standalone entity declaration",
			xml:  `<!ENTITY foo "bar"><document version="1.0"><title>T</title><section><heading>H</heading></section></document>`,
		},
		{
			name: "billion laughs entity bomb",
			xml: `<?xml version="1.0"?>
<!DOCTYPE lolz [
  <!ENTITY lol "lol">
  <!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
  <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">
  <!ENTITY lol4 "&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;&lol3;">
]>
<document version="1.0"><title>&lol4;</title><section><heading>H</heading></section></document>`,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			res := Validate([]byte(tc.xml))
			if res.Valid {
				t.Fatalf("expected %s to be rejected", tc.name)
			}
			if len(res.Errors) == 0 {
				t.Fatalf("expected structured errors for %s", tc.name)
			}
		})
	}
}

func TestAllowsDoctypeLikeTextInCommentAndCDATA(t *testing.T) {
	doc := `<?xml version="1.0" encoding="UTF-8"?>
<!-- Do not use <!DOCTYPE foo> in documents -->
<document version="1.0">
  <title>Security Note</title>
  <section id="s1">
    <heading>Example</heading>
    <code language="xml"><![CDATA[<!DOCTYPE html>]]></code>
  </section>
</document>`
	res := Validate([]byte(doc))
	if !res.Valid {
		t.Fatalf("expected comment/CDATA text to be allowed, got: %+v", res.Errors)
	}
}

func TestResourceLimits(t *testing.T) {
	t.Run("max bytes", func(t *testing.T) {
		doc := `<document version="1.0"><title>Big</title><section><heading>H</heading><paragraph>` + strings.Repeat("a", 500) + `</paragraph></section></document>`
		res := ValidateWithOptions([]byte(doc), Options{MaxBytes: 120})
		if res.Valid {
			t.Fatal("expected max bytes error")
		}
		assertHasCode(t, res, "max_bytes_exceeded")
	})

	t.Run("max depth", func(t *testing.T) {
		var b strings.Builder
		b.WriteString(`<document version="1.0"><title>Deep</title>`)
		for i := 0; i < 10; i++ {
			b.WriteString(`<section><heading>H</heading>`)
		}
		for i := 0; i < 10; i++ {
			b.WriteString(`</section>`)
		}
		b.WriteString(`</document>`)

		res := ValidateWithOptions([]byte(b.String()), Options{MaxDepth: 5})
		if res.Valid {
			t.Fatal("expected max depth error")
		}
		assertHasCode(t, res, "max_depth_exceeded")
	})

	t.Run("max nodes", func(t *testing.T) {
		var b strings.Builder
		b.WriteString(`<document version="1.0"><title>Many</title><section><heading>H</heading>`)
		for i := 0; i < 30; i++ {
			fmt.Fprintf(&b, `<paragraph>p%d</paragraph>`, i)
		}
		b.WriteString(`</section></document>`)

		res := ValidateWithOptions([]byte(b.String()), Options{MaxNodes: 10})
		if res.Valid {
			t.Fatal("expected max nodes error")
		}
		assertHasCode(t, res, "max_nodes_exceeded")
	})
}

func TestURLAndAssetPathSafety(t *testing.T) {
	cases := []struct {
		name string
		xml  string
		code string
	}{
		{
			name: "javascript link",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><paragraph><link href="javascript:alert(1)">x</link></paragraph></section></document>`,
			code: "unsafe_url",
		},
		{
			name: "data url link",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><paragraph><link href="data:text/html,hi">x</link></paragraph></section></document>`,
			code: "unsafe_url",
		},
		{
			name: "protocol relative link",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><paragraph><link href="//evil.example/x">x</link></paragraph></section></document>`,
			code: "unsafe_url",
		},
		{
			name: "unsafe reference url",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading></section><references><reference id="r1"><title>Ref</title><url>javascript:void(0)</url></reference></references></document>`,
			code: "unsafe_url",
		},
		{
			name: "figure path traversal",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><figure src="../secrets.png" alt="bad"/></section></document>`,
			code: "unsafe_asset_path",
		},
		{
			name: "figure leading slash",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><figure src="/etc/hosts" alt="bad"/></section></document>`,
			code: "unsafe_asset_path",
		},
		{
			name: "figure url scheme",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><figure src="https://evil.example/a.png" alt="bad"/></section></document>`,
			code: "unsafe_asset_path",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			res := Validate([]byte(tc.xml))
			if res.Valid {
				t.Fatalf("expected %s to fail", tc.name)
			}
			assertHasCode(t, res, tc.code)
		})
	}

	valid := `<document version="1.0"><title>T</title><section><heading>H</heading>
	<paragraph><link href="https://example.com">a</link> <link href="http://example.com">b</link> <link href="mailto:a@example.com">c</link> <link href="#sec">d</link></paragraph>
	<figure src="images/arch.png" alt="Architecture diagram"/>
	</section></document>`
	if res := Validate([]byte(valid)); !res.Valid {
		t.Fatalf("expected valid URLs and relative asset path, got: %+v", res.Errors)
	}
}

func TestSchemaRules(t *testing.T) {
	cases := []struct {
		name string
		xml  string
		code string
	}{
		{
			name: "duplicate IDs",
			xml:  `<document version="1.0"><title>T</title><section id="dup"><heading>H1</heading></section><section id="dup"><heading>H2</heading></section></document>`,
			code: "duplicate_id",
		},
		{
			name: "missing link href",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><paragraph><link>x</link></paragraph></section></document>`,
			code: "missing_attribute",
		},
		{
			name: "missing cite ref",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><paragraph><cite>[1]</cite></paragraph></section></document>`,
			code: "missing_attribute",
		},
		{
			name: "missing figure alt",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><figure src="a.png"/></section></document>`,
			code: "missing_attribute",
		},
		{
			name: "invalid chart type",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><chart type="pie"><series name="s"><point label="a" value="1"/></series></chart></section></document>`,
			code: "invalid_enum",
		},
		{
			name: "non-finite chart point",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><chart type="bar"><series name="s"><point label="a" value="NaN"/></series></chart></section></document>`,
			code: "invalid_number",
		},
		{
			name: "infinite chart point",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><chart type="bar"><series name="s"><point label="a" value="+Inf"/></series></chart></section></document>`,
			code: "invalid_number",
		},
		{
			name: "invalid callout kind",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><callout kind="danger"><paragraph>x</paragraph></callout></section></document>`,
			code: "invalid_enum",
		},
		{
			name: "missing reference id",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading></section><references><reference><title>R</title></reference></references></document>`,
			code: "missing_attribute",
		},
		{
			name: "missing series name",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><chart type="line"><series><point label="a" value="1"/></series></chart></section></document>`,
			code: "missing_attribute",
		},
		{
			name: "missing point label",
			xml:  `<document version="1.0"><title>T</title><section><heading>H</heading><chart type="line"><series name="s"><point value="1"/></series></chart></section></document>`,
			code: "missing_attribute",
		},
		{
			name: "missing title",
			xml:  `<document version="1.0"><section><heading>H</heading></section></document>`,
			code: "missing_element",
		},
		{
			name: "missing section",
			xml:  `<document version="1.0"><title>Only Title</title></document>`,
			code: "missing_element",
		},
		{
			name: "wrong version",
			xml:  `<document version="2.0"><title>T</title><section><heading>H</heading></section></document>`,
			code: "invalid_version",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			res := Validate([]byte(tc.xml))
			if res.Valid {
				t.Fatalf("expected %s to fail", tc.name)
			}
			assertHasCode(t, res, tc.code)
		})
	}
}

func assertHasCode(t *testing.T, res ValidationResult, want string) {
	t.Helper()
	for _, e := range res.Errors {
		if e.Code == want {
			return
		}
	}
	t.Fatalf("expected error code %q, got errors: %+v", want, res.Errors)
}
