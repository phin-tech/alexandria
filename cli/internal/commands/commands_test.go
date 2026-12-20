package commands

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCLIValidatePublishGetSmoke(t *testing.T) {
	examplePath := filepath.Join("..", "..", "..", "spec", "examples", "istio-migration.xml")
	exampleXML, err := os.ReadFile(examplePath)
	if err != nil {
		t.Fatalf("read example XML: %v", err)
	}
	contextPath := filepath.Join("..", "..", "..", "spec", "examples", "istio-manifest-context.json")

	var capturedPublish map[string]any
	mux := http.NewServeMux()
	mux.HandleFunc("POST /api/v1/validate", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"valid":true,"summary":{"title":"Istio Migration Proposal"}}`))
	})
	mux.HandleFunc("POST /api/v1/documents", func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&capturedPublish)
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"document":{"id":"doc-istio","slug":"istio","title":"Istio Migration Proposal","visibility":"shared","latest_version":1},"version":{"version":1}}`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-istio/versions/latest/source", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/xml")
		_, _ = w.Write(exampleXML)
	})
	mux.HandleFunc("GET /api/v1/documents/doc-istio/versions/latest/manifest", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"provenance":{"agent":"architecture-assistant"}}`))
	})

	srv := httptest.NewServer(mux)
	defer srv.Close()

	cfgPath := filepath.Join(t.TempDir(), "config.json")

	// 1. validate --local-only
	out, err := runCLI(nil, "--config", cfgPath, "validate", "--local-only", examplePath)
	if err != nil {
		t.Fatalf("validate --local-only failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "VALID") || !strings.Contains(out, "Istio Migration Proposal") {
		t.Errorf("unexpected validate output:\n%s", out)
	}

	// 2. publish with combined context+provenance JSON file
	out, err = runCLI(nil,
		"--config", cfgPath,
		"--url", srv.URL,
		"--token", "test-tok",
		"publish",
		"--visibility", "shared",
		"--context", contextPath,
		examplePath,
	)
	if err != nil {
		t.Fatalf("publish failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "PUBLISHED") || !strings.Contains(out, "doc-istio") {
		t.Errorf("unexpected publish output:\n%s", out)
	}
	if capturedPublish["provenance"] == nil || capturedPublish["context"] == nil {
		t.Errorf("expected provenance and context to be extracted from combined JSON file, got %+v", capturedPublish)
	}

	// 3. get --format source
	out, err = runCLI(nil, "--config", cfgPath, "--url", srv.URL, "get", "doc-istio", "--format", "source")
	if err != nil {
		t.Fatalf("get source failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "<title>Istio Migration Proposal</title>") {
		t.Errorf("unexpected get source output:\n%s", out)
	}

	// 4. get --format manifest
	out, err = runCLI(nil, "--config", cfgPath, "--url", srv.URL, "get", "doc-istio", "--format", "manifest")
	if err != nil {
		t.Fatalf("get manifest failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "architecture-assistant") {
		t.Errorf("unexpected get manifest output:\n%s", out)
	}

	// 5. validate invalid XML via stdin returns error
	_, err = runCLI(strings.NewReader(`<!DOCTYPE x><document version="1.0"/>`), "--config", cfgPath, "validate", "--local-only", "-")
	if err == nil {
		t.Fatal("expected validate of DOCTYPE XML to fail")
	}
}

func runCLI(stdin *strings.Reader, args ...string) (string, error) {
	cmd := NewRootCmd()
	var stdout, stderr bytes.Buffer
	cmd.SetOut(&stdout)
	cmd.SetErr(&stderr)
	if stdin != nil {
		cmd.SetIn(stdin)
	}
	cmd.SetArgs(args)
	err := cmd.Execute()
	return stdout.String() + stderr.String(), err
}
