package client

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestClientRoundTrip(t *testing.T) {
	var seenAuth string
	var seenMultipartAsset []byte
	var seenProvenance string
	var seenContext string

	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/v1/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"status":"ok","version":"1.0.0"}`))
	})
	mux.HandleFunc("POST /api/v1/auth/register", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"token":"tok_reg","user":{"id":"u1","email":"a@example.com","name":"Alice"}}`))
	})
	mux.HandleFunc("POST /api/v1/auth/tokens", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"token":"tok_login","token_info":{"id":"t1","name":"cli"}}`))
	})
	mux.HandleFunc("GET /api/v1/auth/tokens", func(w http.ResponseWriter, r *http.Request) {
		seenAuth = r.Header.Get("Authorization")
		_, _ = w.Write([]byte(`{"tokens":[{"id":"t1","name":"cli"}]}`))
	})
	mux.HandleFunc("DELETE /api/v1/auth/tokens/t1", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})
	mux.HandleFunc("POST /api/v1/validate", func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		if strings.Contains(string(b), "INVALID") {
			w.WriteHeader(http.StatusUnprocessableEntity)
			_, _ = w.Write([]byte(`{"valid":false,"errors":[{"path":"/bad","line":1,"message":"bad xml"}]}`))
			return
		}
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"valid":true,"summary":{"title":"Valid Doc","sections":1}}`))
	})
	mux.HandleFunc("GET /api/v1/documents", func(w http.ResponseWriter, r *http.Request) {
		seenAuth = r.Header.Get("Authorization")
		if r.URL.Query().Get("tag") != "istio" {
			t.Errorf("expected tag=istio, got %q", r.URL.RawQuery)
		}
		_, _ = w.Write([]byte(`{"documents":[{"id":"doc-1","title":"Istio","visibility":"shared","latest_version":2}]}`))
	})
	mux.HandleFunc("POST /api/v1/documents", func(w http.ResponseWriter, r *http.Request) {
		seenAuth = r.Header.Get("Authorization")
		if strings.HasPrefix(r.Header.Get("Content-Type"), "multipart/form-data") {
			if err := r.ParseMultipartForm(4 << 20); err != nil {
				t.Errorf("parse multipart: %v", err)
			}
			seenProvenance = r.FormValue("provenance")
			seenContext = r.FormValue("context")
			files := r.MultipartForm.File["assets"]
			if len(files) != 1 {
				t.Errorf("expected 1 asset file, got %d", len(files))
			} else {
				f, _ := files[0].Open()
				seenMultipartAsset, _ = io.ReadAll(f)
				_ = f.Close()
			}
		}
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"document":{"id":"doc-1","title":"Istio","visibility":"shared","latest_version":1},"version":{"version":1}}`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"id":"doc-1","title":"Istio","visibility":"shared","latest_version":2}`))
	})
	mux.HandleFunc("PATCH /api/v1/documents/doc-1", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"id":"doc-1","title":"Istio","visibility":"private","latest_version":2}`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1/versions", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"versions":[{"version":2},{"version":1}]}`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1/versions/2", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":2,"status":"review"}`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1/versions/latest/source", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/xml")
		_, _ = w.Write([]byte(`<document version="1.0"><title>Istio</title><section><heading>H</heading></section></document>`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1/versions/latest/rendered", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = w.Write([]byte(`<!doctype html><h1>Istio</h1>`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1/versions/latest/manifest", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"provenance":{"agent":"bot"},"context":[{"label":"c1"}]}`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1/versions/latest/ast", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"type":"document","title":"Istio"}`))
	})
	mux.HandleFunc("GET /api/v1/documents/doc-1/versions/latest/assets/diagram.png", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write([]byte{0x89, 0x50, 0x4e, 0x47})
	})
	mux.HandleFunc("GET /api/v1/documents/missing", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNotFound)
		_, _ = w.Write([]byte(`{"error":"document not found"}`))
	})

	srv := httptest.NewServer(mux)
	defer srv.Close()

	ctx := context.Background()
	c := New(srv.URL, WithToken("secret-token"))

	if h, err := c.Health(ctx); err != nil || h.Status != "ok" {
		t.Fatalf("Health failed: %v %+v", err, h)
	}
	if reg, err := c.Register(ctx, RegisterRequest{Email: "a@example.com", Password: "password123"}); err != nil || reg.Token != "tok_reg" {
		t.Fatalf("Register failed: %v %+v", err, reg)
	}
	if tok, err := c.CreateToken(ctx, CreateTokenRequest{Email: "a@example.com", Password: "password123"}); err != nil || tok.Token != "tok_login" {
		t.Fatalf("CreateToken failed: %v %+v", err, tok)
	}
	if toks, err := c.ListTokens(ctx); err != nil || len(toks) != 1 || seenAuth != "Bearer secret-token" {
		t.Fatalf("ListTokens failed: %v %+v auth=%q", err, toks, seenAuth)
	}
	if err := c.RevokeToken(ctx, "t1"); err != nil {
		t.Fatalf("RevokeToken failed: %v", err)
	}

	// Validate 200
	vr, err := c.ValidateXML(ctx, `<document version="1.0"/>`)
	if err != nil || !vr.Valid || vr.StatusCode != 200 {
		t.Fatalf("ValidateXML 200 failed: %v %+v", err, vr)
	}
	// Validate 422
	vr422, err := c.ValidateXML(ctx, `<INVALID/>`)
	if err != nil || vr422.Valid || vr422.StatusCode != 422 || len(vr422.Errors) != 1 {
		t.Fatalf("ValidateXML 422 failed: %v %+v", err, vr422)
	}

	// ListDocuments
	docs, err := c.ListDocuments(ctx, ListDocumentsOptions{Tag: "istio"})
	if err != nil || len(docs) != 1 || docs[0].ID != "doc-1" {
		t.Fatalf("ListDocuments failed: %v %+v", err, docs)
	}

	// Multipart publish with asset, provenance, context
	pub, err := c.PublishDocument(ctx, PublishRequest{
		XML:        `<document version="1.0"><title>Istio</title><section><heading>H</heading></section></document>`,
		Visibility: "shared",
		Provenance: json.RawMessage(`{"agent":"tester"}`),
		Context:    json.RawMessage(`[{"label":"note"}]`),
		Assets: []AssetUpload{
			{Name: "images/arch.png", ContentType: "image/png", Data: []byte("PNGDATA")},
		},
	})
	if err != nil || pub.Document.ID != "doc-1" || pub.Version.Version != 1 {
		t.Fatalf("PublishDocument multipart failed: %v %+v", err, pub)
	}
	if string(seenMultipartAsset) != "PNGDATA" {
		t.Errorf("unexpected multipart asset bytes: %q", string(seenMultipartAsset))
	}
	if seenProvenance != `{"agent":"tester"}` || seenContext != `[{"label":"note"}]` {
		t.Errorf("unexpected multipart metadata: prov=%q ctx=%q", seenProvenance, seenContext)
	}

	// Get/Patch/Versions/Source/Rendered/Manifest/AST/Asset
	if doc, err := c.GetDocument(ctx, "doc-1"); err != nil || doc.Title != "Istio" {
		t.Fatalf("GetDocument failed: %v %+v", err, doc)
	}
	if doc, err := c.UpdateVisibility(ctx, "doc-1", "private"); err != nil || doc.Visibility != "private" {
		t.Fatalf("UpdateVisibility failed: %v %+v", err, doc)
	}
	if vers, err := c.ListVersions(ctx, "doc-1"); err != nil || len(vers) != 2 {
		t.Fatalf("ListVersions failed: %v %+v", err, vers)
	}
	if v, err := c.GetVersion(ctx, "doc-1", "2"); err != nil || v.Version != 2 {
		t.Fatalf("GetVersion failed: %v %+v", err, v)
	}
	if src, err := c.GetSource(ctx, "doc-1", ""); err != nil || !strings.Contains(src, "<document") {
		t.Fatalf("GetSource failed: %v %q", err, src)
	}
	if html, err := c.GetRendered(ctx, "doc-1", "latest"); err != nil || !strings.Contains(html, "<h1>Istio</h1>") {
		t.Fatalf("GetRendered failed: %v %q", err, html)
	}
	if m, err := c.GetManifest(ctx, "doc-1", "latest"); err != nil || !strings.Contains(string(m), `"agent":"bot"`) {
		t.Fatalf("GetManifest failed: %v %q", err, string(m))
	}
	if ast, err := c.GetAST(ctx, "doc-1", "latest"); err != nil || !strings.Contains(string(ast), `"type":"document"`) {
		t.Fatalf("GetAST failed: %v %q", err, string(ast))
	}
	if asset, err := c.GetAsset(ctx, "doc-1", "latest", "diagram.png"); err != nil || asset.ContentType != "image/png" || len(asset.Data) != 4 {
		t.Fatalf("GetAsset failed: %v %+v", err, asset)
	}

	// APIError handling
	_, err = c.GetDocument(ctx, "missing")
	var apiErr *APIError
	if !errors.As(err, &apiErr) || apiErr.StatusCode != 404 || apiErr.Message != "document not found" {
		t.Fatalf("expected 404 APIError, got %v", err)
	}
}
