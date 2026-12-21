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

func TestCLIV2CollaborationAnnotationsAndReader(t *testing.T) {
	var (
		seenReaderQuery string
		seenSetCollab   map[string]string
		seenRemovedUser bool
		seenAnnotQuery  string
		seenAnnotReq    map[string]any
		seenReviewReq   map[string]any
		seenIncorpReq   map[string]any
	)

	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/v1/documents/doc-v2/versions/latest/rendered", func(w http.ResponseWriter, r *http.Request) {
		seenReaderQuery = r.URL.Query().Get("reader")
		w.Header().Set("Content-Type", "text/html")
		_, _ = w.Write([]byte(`<!doctype html><header>Reader Bar</header><main>Body</main>`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-v2/collaborators", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"owner":{"user_id":"u1","email":"owner@example.com","name":"Owner","role":"author","is_owner":true},"collaborators":[{"user_id":"u2","email":"ed@example.com","role":"editor"}]}`))
	})
	mux.HandleFunc("POST /api/v1/documents/doc-v2/collaborators", func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&seenSetCollab)
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"collaborator":{"user_id":"u3","email":"bob@example.com","role":"commenter"}}`))
	})
	mux.HandleFunc("DELETE /api/v1/documents/doc-v2/collaborators/u3", func(w http.ResponseWriter, r *http.Request) {
		seenRemovedUser = true
		w.WriteHeader(http.StatusNoContent)
	})
	mux.HandleFunc("GET /api/v1/documents/doc-v2/annotations", func(w http.ResponseWriter, r *http.Request) {
		seenAnnotQuery = r.URL.RawQuery
		_, _ = w.Write([]byte(`{"annotations":[{"id":"ann-1","node_id":"p1","kind":"definition","term":"Envoy","body":"L7 proxy","status":"open"}]}`))
	})
	mux.HandleFunc("POST /api/v1/documents/doc-v2/annotations", func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&seenAnnotReq)
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"annotation":{"id":"ann-2","node_id":"p1","kind":"definition","term":"Envoy","body":"Sidecar proxy","status":"open"}}`))
	})
	mux.HandleFunc("PATCH /api/v1/documents/doc-v2/annotations/ann-2", func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&seenReviewReq)
		_, _ = w.Write([]byte(`{"annotation":{"id":"ann-2","node_id":"p1","kind":"definition","term":"Envoy","body":"Sidecar proxy","status":"revised"}}`))
	})
	mux.HandleFunc("POST /api/v1/documents/doc-v2/incorporate", func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&seenIncorpReq)
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"document":{"id":"doc-v2","latest_version":3},"version":{"version":3}}`))
	})

	srv := httptest.NewServer(mux)
	defer srv.Close()

	cfgPath := filepath.Join(t.TempDir(), "config.json")
	base := []string{"--config", cfgPath, "--url", srv.URL, "--token", "tok"}

	// 1. get --format rendered --reader
	out, err := runCLI(nil, append(base, "get", "doc-v2", "--format", "rendered", "--reader")...)
	if err != nil {
		t.Fatalf("get rendered --reader failed: %v\n%s", err, out)
	}
	if seenReaderQuery != "1" || !strings.Contains(out, "Reader Bar") {
		t.Errorf("unexpected rendered reader result: query=%q out=%s", seenReaderQuery, out)
	}

	// 2. collaborators list
	out, err = runCLI(nil, append(base, "collaborators", "doc-v2", "list")...)
	if err != nil {
		t.Fatalf("collaborators list failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "owner@example.com") || !strings.Contains(out, "ed@example.com") {
		t.Errorf("unexpected collaborators list output:\n%s", out)
	}

	// 3. collaborators set --json
	out, err = runCLI(nil, append(base, "collaborators", "doc-v2", "set", "bob@example.com", "commenter", "--json")...)
	if err != nil {
		t.Fatalf("collaborators set failed: %v\n%s", err, out)
	}
	if seenSetCollab["email"] != "bob@example.com" || seenSetCollab["role"] != "commenter" {
		t.Errorf("unexpected collaborators set payload: %+v", seenSetCollab)
	}

	// 4. collaborators remove
	out, err = runCLI(nil, append(base, "collaborators", "doc-v2", "remove", "u3", "--json")...)
	if err != nil {
		t.Fatalf("collaborators remove failed: %v\n%s", err, out)
	}
	if !seenRemovedUser || !strings.Contains(out, `"removed": true`) {
		t.Errorf("unexpected collaborators remove result: removed=%v out=%s", seenRemovedUser, out)
	}

	// 5. annotations list with filters
	out, err = runCLI(nil, append(base, "annotations", "doc-v2", "--status", "open", "--kind", "definition", "--node", "p1", "--version", "2")...)
	if err != nil {
		t.Fatalf("annotations failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "ann-1") || !strings.Contains(out, "L7 proxy") {
		t.Errorf("unexpected annotations output:\n%s", out)
	}
	for _, want := range []string{"status=open", "kind=definition", "node_id=p1", "version=2"} {
		if !strings.Contains(seenAnnotQuery, want) {
			t.Errorf("expected %q in annotations query %q", want, seenAnnotQuery)
		}
	}

	// 6. annotate
	out, err = runCLI(nil, append(base,
		"annotate", "doc-v2",
		"--node", "p1",
		"--kind", "definition",
		"--term", "Envoy",
		"--title", "Data plane",
		"--quote", "Envoy proxy",
		"--body", "Sidecar proxy",
		"--version", "2",
		"--agent", "explainer",
		"--model", "claude",
		"--harness", "cli",
	)...)
	if err != nil {
		t.Fatalf("annotate failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "CREATED") || !strings.Contains(out, "ann-2") {
		t.Errorf("unexpected annotate output:\n%s", out)
	}
	origin, _ := seenAnnotReq["origin"].(map[string]any)
	if origin["agent"] != "explainer" || origin["model"] != "claude" || origin["harness"] != "cli" {
		t.Errorf("unexpected annotate origin: %+v", seenAnnotReq)
	}

	// 7. review
	out, err = runCLI(nil, append(base,
		"review", "doc-v2", "ann-2",
		"--status", "revised",
		"--note", "Clarified",
		"--body", "L7 sidecar proxy",
		"--term", "Envoy Proxy",
		"--title", "Data Plane Proxy",
		"--json",
	)...)
	if err != nil {
		t.Fatalf("review failed: %v\n%s", err, out)
	}
	if seenReviewReq["status"] != "revised" || seenReviewReq["reviewer_note"] != "Clarified" || seenReviewReq["resolution_body"] != "L7 sidecar proxy" {
		t.Errorf("unexpected review payload: %+v", seenReviewReq)
	}

	// 8. incorporate
	out, err = runCLI(nil, append(base, "incorporate", "doc-v2", "--ids", "ann-1,ann-2")...)
	if err != nil {
		t.Fatalf("incorporate failed: %v\n%s", err, out)
	}
	if !strings.Contains(out, "INCORPORATED") || !strings.Contains(out, "v3") {
		t.Errorf("unexpected incorporate output:\n%s", out)
	}
	ids, _ := seenIncorpReq["annotation_ids"].([]any)
	if len(ids) != 2 || ids[0] != "ann-1" || ids[1] != "ann-2" {
		t.Errorf("unexpected incorporate annotation_ids: %+v", seenIncorpReq)
	}

	// 9. annotate kind=definition without --term fails
	_, err = runCLI(nil, append(base, "annotate", "doc-v2", "--node", "p1", "--kind", "definition", "--body", "Missing term")...)
	if err == nil {
		t.Fatal("expected annotate definition without --term to fail")
	}

	// 10. collaborators set with invalid role fails
	_, err = runCLI(nil, append(base, "collaborators", "doc-v2", "set", "x@example.com", "admin")...)
	if err == nil {
		t.Fatal("expected invalid role to fail")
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
