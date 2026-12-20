package client

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const DefaultTimeout = 30 * time.Second

// Client is a typed HTTP client for the Alexandria v1 API.
type Client struct {
	baseURL    string
	token      string
	httpClient *http.Client
}

// Option configures a Client.
type Option func(*Client)

// WithToken sets the bearer token used on requests.
func WithToken(token string) Option {
	return func(c *Client) {
		c.token = strings.TrimSpace(token)
	}
}

// WithTimeout configures the HTTP client timeout.
func WithTimeout(d time.Duration) Option {
	return func(c *Client) {
		if d > 0 {
			c.httpClient.Timeout = d
		}
	}
}

// WithHTTPClient replaces the underlying *http.Client.
func WithHTTPClient(hc *http.Client) Option {
	return func(c *Client) {
		if hc != nil {
			c.httpClient = hc
		}
	}
}

// New constructs a Client targeting baseURL.
func New(baseURL string, opts ...Option) *Client {
	c := &Client{
		baseURL: strings.TrimRight(strings.TrimSpace(baseURL), "/"),
		httpClient: &http.Client{
			Timeout: DefaultTimeout,
		},
	}
	for _, opt := range opts {
		if opt != nil {
			opt(c)
		}
	}
	return c
}

// BaseURL returns the normalized base URL.
func (c *Client) BaseURL() string {
	return c.baseURL
}

// HasToken reports whether a bearer token is configured.
func (c *Client) HasToken() bool {
	return c.token != ""
}

// Health calls GET /api/v1/health.
func (c *Client) Health(ctx context.Context) (*HealthResponse, error) {
	body, _, status, err := c.do(ctx, http.MethodGet, "/api/v1/health", nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	out := &HealthResponse{Raw: append(json.RawMessage(nil), body...)}
	_ = json.Unmarshal(body, out)
	return out, nil
}

// Register calls POST /api/v1/auth/register.
func (c *Client) Register(ctx context.Context, req RegisterRequest) (*AuthResponse, error) {
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal register request: %w", err)
	}
	body, _, status, err := c.do(ctx, http.MethodPost, "/api/v1/auth/register", bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return parseAuthResponse(body)
}

// CreateToken calls POST /api/v1/auth/tokens.
func (c *Client) CreateToken(ctx context.Context, req CreateTokenRequest) (*AuthResponse, error) {
	if req.Name == "" {
		req.Name = "cli"
	}
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal token request: %w", err)
	}
	body, _, status, err := c.do(ctx, http.MethodPost, "/api/v1/auth/tokens", bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return parseAuthResponse(body)
}

// ListTokens calls GET /api/v1/auth/tokens.
func (c *Client) ListTokens(ctx context.Context) ([]TokenInfo, error) {
	body, _, status, err := c.do(ctx, http.MethodGet, "/api/v1/auth/tokens", nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var tokens []TokenInfo
	if err := unmarshalList(body, &tokens, "tokens", "data"); err != nil {
		return nil, fmt.Errorf("parse tokens response: %w", err)
	}
	return tokens, nil
}

// RevokeToken calls DELETE /api/v1/auth/tokens/{id}.
func (c *Client) RevokeToken(ctx context.Context, id string) error {
	path := "/api/v1/auth/tokens/" + url.PathEscape(id)
	body, _, status, err := c.do(ctx, http.MethodDelete, path, nil, "", "application/json")
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return parseAPIError(status, body)
	}
	return nil
}

// ValidateXML calls POST /api/v1/validate. Both HTTP 200 (valid) and HTTP 422
// (invalid with structured errors) return a populated *ValidateResponse and nil error.
func (c *Client) ValidateXML(ctx context.Context, xmlContent string) (*ValidateResponse, error) {
	body, _, status, err := c.do(ctx, http.MethodPost, "/api/v1/validate", strings.NewReader(xmlContent), "application/xml", "application/json")
	if err != nil {
		return nil, err
	}
	if status != http.StatusOK && status != http.StatusUnprocessableEntity {
		return nil, parseAPIError(status, body)
	}
	res := &ValidateResponse{
		StatusCode: status,
		Valid:      status == http.StatusOK,
		Raw:        append(json.RawMessage(nil), body...),
	}
	if len(bytes.TrimSpace(body)) > 0 {
		var envelope struct {
			Valid   *bool             `json:"valid"`
			Errors  []ValidationError `json:"errors"`
			Summary json.RawMessage   `json:"summary"`
			AST     json.RawMessage   `json:"ast"`
		}
		if err := json.Unmarshal(body, &envelope); err != nil {
			if status == http.StatusUnprocessableEntity {
				return nil, parseAPIError(status, body)
			}
			return nil, fmt.Errorf("parse validate response: %w", err)
		}
		if envelope.Valid != nil {
			res.Valid = *envelope.Valid
		}
		res.Errors = envelope.Errors
		res.Summary = envelope.Summary
		res.AST = envelope.AST
	}
	return res, nil
}

// ListDocuments calls GET /api/v1/documents with optional filters.
func (c *Client) ListDocuments(ctx context.Context, opts ListDocumentsOptions) ([]Document, error) {
	q := url.Values{}
	if opts.Query != "" {
		q.Set("q", opts.Query)
	}
	if opts.Tag != "" {
		q.Set("tag", opts.Tag)
	}
	if opts.Visibility != "" {
		q.Set("visibility", opts.Visibility)
	}
	path := "/api/v1/documents"
	if enc := q.Encode(); enc != "" {
		path += "?" + enc
	}
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var docs []Document
	if err := unmarshalList(body, &docs, "documents", "data"); err != nil {
		return nil, fmt.Errorf("parse documents response: %w", err)
	}
	return docs, nil
}

// PublishDocument calls POST /api/v1/documents (JSON or multipart when assets are present).
func (c *Client) PublishDocument(ctx context.Context, req PublishRequest) (*PublishResponse, error) {
	return c.publish(ctx, "/api/v1/documents", req, true)
}

// PublishVersion calls POST /api/v1/documents/{id}/versions (JSON or multipart when assets are present).
func (c *Client) PublishVersion(ctx context.Context, docID string, req PublishRequest) (*PublishResponse, error) {
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/versions"
	return c.publish(ctx, path, req, false)
}

func (c *Client) publish(ctx context.Context, path string, req PublishRequest, includeDocFields bool) (*PublishResponse, error) {
	var (
		reader      io.Reader
		contentType string
		err         error
	)
	if len(req.Assets) > 0 {
		reader, contentType, err = buildMultipartPublish(req, includeDocFields)
		if err != nil {
			return nil, err
		}
	} else {
		payload := map[string]any{"xml": req.XML}
		if includeDocFields {
			if req.Visibility != "" {
				payload["visibility"] = req.Visibility
			}
			if req.Slug != "" {
				payload["slug"] = req.Slug
			}
		}
		if len(bytes.TrimSpace(req.Provenance)) > 0 {
			payload["provenance"] = json.RawMessage(req.Provenance)
		}
		if len(bytes.TrimSpace(req.Context)) > 0 {
			payload["context"] = json.RawMessage(req.Context)
		}
		raw, mErr := json.Marshal(payload)
		if mErr != nil {
			return nil, fmt.Errorf("marshal publish request: %w", mErr)
		}
		reader = bytes.NewReader(raw)
		contentType = "application/json"
	}

	body, _, status, err := c.do(ctx, http.MethodPost, path, reader, contentType, "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return parsePublishResponse(body)
}

func buildMultipartPublish(req PublishRequest, includeDocFields bool) (io.Reader, string, error) {
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)

	if err := mw.WriteField("xml", req.XML); err != nil {
		return nil, "", fmt.Errorf("write xml field: %w", err)
	}
	if includeDocFields {
		if req.Visibility != "" {
			if err := mw.WriteField("visibility", req.Visibility); err != nil {
				return nil, "", fmt.Errorf("write visibility field: %w", err)
			}
		}
		if req.Slug != "" {
			if err := mw.WriteField("slug", req.Slug); err != nil {
				return nil, "", fmt.Errorf("write slug field: %w", err)
			}
		}
	}
	if len(bytes.TrimSpace(req.Provenance)) > 0 {
		if err := mw.WriteField("provenance", string(bytes.TrimSpace(req.Provenance))); err != nil {
			return nil, "", fmt.Errorf("write provenance field: %w", err)
		}
	}
	if len(bytes.TrimSpace(req.Context)) > 0 {
		if err := mw.WriteField("context", string(bytes.TrimSpace(req.Context))); err != nil {
			return nil, "", fmt.Errorf("write context field: %w", err)
		}
	}
	for _, a := range req.Assets {
		safeName := filepath.Base(a.Name)
		ct := a.ContentType
		if ct == "" {
			ct = mime.TypeByExtension(filepath.Ext(safeName))
			if ct == "" {
				ct = http.DetectContentType(a.Data)
			}
		}
		hdr := make(textproto.MIMEHeader)
		hdr.Set("Content-Disposition", fmt.Sprintf(`form-data; name="assets"; filename="%s"`, escapeQuotes(safeName)))
		hdr.Set("Content-Type", ct)
		part, err := mw.CreatePart(hdr)
		if err != nil {
			return nil, "", fmt.Errorf("create asset part %s: %w", safeName, err)
		}
		if _, err := part.Write(a.Data); err != nil {
			return nil, "", fmt.Errorf("write asset part %s: %w", safeName, err)
		}
	}
	if err := mw.Close(); err != nil {
		return nil, "", fmt.Errorf("close multipart writer: %w", err)
	}
	return &buf, mw.FormDataContentType(), nil
}

// GetDocument calls GET /api/v1/documents/{id}.
func (c *Client) GetDocument(ctx context.Context, id string) (*Document, error) {
	path := "/api/v1/documents/" + url.PathEscape(id)
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var doc Document
	if err := unmarshalObject(body, &doc, "document", "data"); err != nil {
		return nil, fmt.Errorf("parse document response: %w", err)
	}
	return &doc, nil
}

// UpdateVisibility calls PATCH /api/v1/documents/{id}.
func (c *Client) UpdateVisibility(ctx context.Context, id, visibility string) (*Document, error) {
	payload, err := json.Marshal(map[string]string{"visibility": visibility})
	if err != nil {
		return nil, err
	}
	path := "/api/v1/documents/" + url.PathEscape(id)
	body, _, status, err := c.do(ctx, http.MethodPatch, path, bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var doc Document
	if err := unmarshalObject(body, &doc, "document", "data"); err != nil {
		return nil, fmt.Errorf("parse document response: %w", err)
	}
	return &doc, nil
}

// ListVersions calls GET /api/v1/documents/{id}/versions.
func (c *Client) ListVersions(ctx context.Context, id string) ([]Version, error) {
	path := "/api/v1/documents/" + url.PathEscape(id) + "/versions"
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var versions []Version
	if err := unmarshalList(body, &versions, "versions", "data"); err != nil {
		return nil, fmt.Errorf("parse versions response: %w", err)
	}
	return versions, nil
}

// GetVersion calls GET /api/v1/documents/{id}/versions/{version}.
func (c *Client) GetVersion(ctx context.Context, id, version string) (*Version, error) {
	path := versionPath(id, version)
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var ver Version
	if err := unmarshalObject(body, &ver, "version", "data"); err != nil {
		return nil, fmt.Errorf("parse version response: %w", err)
	}
	return &ver, nil
}

// GetSource calls GET /api/v1/documents/{id}/versions/{version}/source.
func (c *Client) GetSource(ctx context.Context, id, version string) (string, error) {
	body, _, status, err := c.do(ctx, http.MethodGet, versionPath(id, version)+"/source", nil, "", "application/xml")
	if err != nil {
		return "", err
	}
	if status < 200 || status >= 300 {
		return "", parseAPIError(status, body)
	}
	return string(body), nil
}

// GetRendered calls GET /api/v1/documents/{id}/versions/{version}/rendered.
func (c *Client) GetRendered(ctx context.Context, id, version string) (string, error) {
	return c.GetRenderedWithOptions(ctx, id, version, false)
}

// GetRenderedWithOptions calls GET /api/v1/documents/{id}/versions/{version}/rendered,
// appending ?reader=1 when reader is true.
func (c *Client) GetRenderedWithOptions(ctx context.Context, id, version string, reader bool) (string, error) {
	path := versionPath(id, version) + "/rendered"
	if reader {
		path += "?reader=1"
	}
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "text/html")
	if err != nil {
		return "", err
	}
	if status < 200 || status >= 300 {
		return "", parseAPIError(status, body)
	}
	return string(body), nil
}

// GetManifest calls GET /api/v1/documents/{id}/versions/{version}/manifest.
func (c *Client) GetManifest(ctx context.Context, id, version string) (json.RawMessage, error) {
	body, _, status, err := c.do(ctx, http.MethodGet, versionPath(id, version)+"/manifest", nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	if !json.Valid(body) {
		return nil, fmt.Errorf("invalid JSON manifest response")
	}
	return append(json.RawMessage(nil), body...), nil
}

// GetAST calls GET /api/v1/documents/{id}/versions/{version}/ast.
func (c *Client) GetAST(ctx context.Context, id, version string) (json.RawMessage, error) {
	body, _, status, err := c.do(ctx, http.MethodGet, versionPath(id, version)+"/ast", nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	if !json.Valid(body) {
		return nil, fmt.Errorf("invalid JSON AST response")
	}
	return append(json.RawMessage(nil), body...), nil
}

// GetAsset calls GET /api/v1/documents/{id}/versions/{version}/assets/{name}.
func (c *Client) GetAsset(ctx context.Context, id, version, name string) (*AssetResponse, error) {
	path := versionPath(id, version) + "/assets/" + url.PathEscape(name)
	body, hdr, status, err := c.do(ctx, http.MethodGet, path, nil, "", "*/*")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return &AssetResponse{
		Data:        body,
		ContentType: hdr.Get("Content-Type"),
	}, nil
}

// ListCollaborators calls GET /api/v1/documents/{id}/collaborators.
func (c *Client) ListCollaborators(ctx context.Context, docID string) (*CollaboratorsResponse, error) {
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/collaborators"
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var out CollaboratorsResponse
	if err := unmarshalObject(body, &out, "data"); err != nil {
		return nil, fmt.Errorf("parse collaborators response: %w", err)
	}
	return &out, nil
}

// SetCollaborator calls POST /api/v1/documents/{id}/collaborators.
func (c *Client) SetCollaborator(ctx context.Context, docID, email, role string) (*Collaborator, error) {
	payload, err := json.Marshal(map[string]string{
		"email": email,
		"role":  role,
	})
	if err != nil {
		return nil, fmt.Errorf("marshal collaborator request: %w", err)
	}
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/collaborators"
	body, _, status, err := c.do(ctx, http.MethodPost, path, bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var col Collaborator
	if err := unmarshalObject(body, &col, "collaborator", "data"); err != nil {
		return nil, fmt.Errorf("parse collaborator response: %w", err)
	}
	return &col, nil
}

// RemoveCollaborator calls DELETE /api/v1/documents/{id}/collaborators/{user_id}.
func (c *Client) RemoveCollaborator(ctx context.Context, docID, userID string) error {
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/collaborators/" + url.PathEscape(userID)
	body, _, status, err := c.do(ctx, http.MethodDelete, path, nil, "", "application/json")
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return parseAPIError(status, body)
	}
	return nil
}

// ListAnnotations calls GET /api/v1/documents/{id}/annotations with optional filters.
func (c *Client) ListAnnotations(ctx context.Context, docID string, opts ListAnnotationsOptions) ([]Annotation, error) {
	q := url.Values{}
	if opts.Status != "" {
		q.Set("status", opts.Status)
	}
	if opts.Kind != "" {
		q.Set("kind", opts.Kind)
	}
	if opts.NodeID != "" {
		q.Set("node_id", opts.NodeID)
	}
	if opts.Version > 0 {
		q.Set("version", strconv.Itoa(opts.Version))
	}
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/annotations"
	if enc := q.Encode(); enc != "" {
		path += "?" + enc
	}
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var anns []Annotation
	if err := unmarshalList(body, &anns, "annotations", "data"); err != nil {
		return nil, fmt.Errorf("parse annotations response: %w", err)
	}
	return anns, nil
}

// CreateAnnotation calls POST /api/v1/documents/{id}/annotations.
func (c *Client) CreateAnnotation(ctx context.Context, docID string, req CreateAnnotationRequest) (*Annotation, error) {
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal annotation request: %w", err)
	}
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/annotations"
	body, _, status, err := c.do(ctx, http.MethodPost, path, bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var ann Annotation
	if err := unmarshalObject(body, &ann, "annotation", "data"); err != nil {
		return nil, fmt.Errorf("parse annotation response: %w", err)
	}
	return &ann, nil
}

// ReviewAnnotation calls PATCH /api/v1/documents/{id}/annotations/{annotation_id}.
func (c *Client) ReviewAnnotation(ctx context.Context, docID, annotationID string, req ReviewAnnotationRequest) (*Annotation, error) {
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal review request: %w", err)
	}
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/annotations/" + url.PathEscape(annotationID)
	body, _, status, err := c.do(ctx, http.MethodPatch, path, bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	var ann Annotation
	if err := unmarshalObject(body, &ann, "annotation", "data"); err != nil {
		return nil, fmt.Errorf("parse annotation response: %w", err)
	}
	return &ann, nil
}

// DeleteAnnotation calls DELETE /api/v1/documents/{id}/annotations/{annotation_id}.
func (c *Client) DeleteAnnotation(ctx context.Context, docID, annotationID string) error {
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/annotations/" + url.PathEscape(annotationID)
	body, _, status, err := c.do(ctx, http.MethodDelete, path, nil, "", "application/json")
	if err != nil {
		return err
	}
	if status < 200 || status >= 300 {
		return parseAPIError(status, body)
	}
	return nil
}

// IncorporateProposals calls POST /api/v1/documents/{id}/incorporate.
func (c *Client) IncorporateProposals(ctx context.Context, docID string, req IncorporateRequest) (*PublishResponse, error) {
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal incorporate request: %w", err)
	}
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/incorporate"
	body, _, status, err := c.do(ctx, http.MethodPost, path, bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return parsePublishResponse(body)
}

// GetDraft calls GET /api/v1/documents/{id}/draft.
func (c *Client) GetDraft(ctx context.Context, docID string) (*DraftResponse, error) {
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/draft"
	body, _, status, err := c.do(ctx, http.MethodGet, path, nil, "", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return parseDraftResponse(body)
}

// ApplyDraftOp calls POST /api/v1/documents/{id}/draft/ops.
func (c *Client) ApplyDraftOp(ctx context.Context, docID string, req DraftOpRequest) (*DraftResponse, error) {
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal draft op request: %w", err)
	}
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/draft/ops"
	body, _, status, err := c.do(ctx, http.MethodPost, path, bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return parseDraftResponse(body)
}

// PublishDraft calls POST /api/v1/documents/{id}/draft/publish.
func (c *Client) PublishDraft(ctx context.Context, docID string, req DraftPublishRequest) (*PublishResponse, error) {
	payload, err := json.Marshal(req)
	if err != nil {
		return nil, fmt.Errorf("marshal draft publish request: %w", err)
	}
	path := "/api/v1/documents/" + url.PathEscape(docID) + "/draft/publish"
	body, _, status, err := c.do(ctx, http.MethodPost, path, bytes.NewReader(payload), "application/json", "application/json")
	if err != nil {
		return nil, err
	}
	if status < 200 || status >= 300 {
		return nil, parseAPIError(status, body)
	}
	return parsePublishResponse(body)
}

func parseDraftResponse(body []byte) (*DraftResponse, error) {
	var out DraftResponse
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("parse draft response: %w", err)
	}
	// If the server returned a bare DraftSnapshot without a "draft" wrapper key.
	if out.Draft.DocumentID == "" && len(out.Draft.Outline) == 0 {
		var bare map[string]json.RawMessage
		if err := json.Unmarshal(body, &bare); err == nil {
			if _, hasDraft := bare["draft"]; !hasDraft {
				if err := json.Unmarshal(body, &out.Draft); err != nil {
					return nil, fmt.Errorf("parse bare draft snapshot: %w", err)
				}
			}
		}
	}
	return &out, nil
}

func versionPath(id, version string) string {
	v := strings.TrimSpace(version)
	if v == "" {
		v = "latest"
	}
	return "/api/v1/documents/" + url.PathEscape(id) + "/versions/" + url.PathEscape(v)
}

func (c *Client) do(ctx context.Context, method, path string, body io.Reader, contentType, accept string) ([]byte, http.Header, int, error) {
	fullURL := c.baseURL + path
	req, err := http.NewRequestWithContext(ctx, method, fullURL, body)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("build request %s %s: %w", method, path, err)
	}
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	resp, err := c.httpClient.Do(req)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("request %s %s: %w", method, path, err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 64*1024*1024))
	if err != nil {
		return nil, resp.Header, resp.StatusCode, fmt.Errorf("read response %s %s: %w", method, path, err)
	}
	return data, resp.Header, resp.StatusCode, nil
}

func parseAPIError(status int, body []byte) *APIError {
	apiErr := &APIError{
		StatusCode: status,
		Body:       string(body),
	}
	var env struct {
		Error   json.RawMessage   `json:"error"`
		Message string            `json:"message"`
		Errors  []ValidationError `json:"errors"`
	}
	if err := json.Unmarshal(body, &env); err == nil {
		if env.Message != "" {
			apiErr.Message = env.Message
		} else if len(env.Error) > 0 {
			var errStr string
			if err := json.Unmarshal(env.Error, &errStr); err == nil {
				apiErr.Message = errStr
			} else {
				var errObj struct {
					Message string            `json:"message"`
					Errors  []ValidationError `json:"errors"`
				}
				if err := json.Unmarshal(env.Error, &errObj); err == nil {
					apiErr.Message = errObj.Message
					if len(errObj.Errors) > 0 {
						apiErr.Errors = errObj.Errors
					}
				}
			}
		}
		if len(env.Errors) > 0 {
			apiErr.Errors = env.Errors
		}
	}
	return apiErr
}

func parseAuthResponse(body []byte) (*AuthResponse, error) {
	var env struct {
		Token     string     `json:"token"`
		TokenInfo *TokenInfo `json:"token_info"`
		TokenMeta *TokenInfo `json:"token_meta"`
		User      *User      `json:"user"`
		Data      *struct {
			Token     string     `json:"token"`
			TokenInfo *TokenInfo `json:"token_info"`
			User      *User      `json:"user"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &env); err != nil {
		return nil, fmt.Errorf("parse auth response: %w", err)
	}
	if env.Data != nil && env.Token == "" {
		return &AuthResponse{
			Token:     env.Data.Token,
			TokenMeta: env.Data.TokenInfo,
			User:      env.Data.User,
		}, nil
	}
	meta := env.TokenInfo
	if meta == nil {
		meta = env.TokenMeta
	}
	return &AuthResponse{
		Token:     env.Token,
		TokenMeta: meta,
		User:      env.User,
	}, nil
}

func parsePublishResponse(body []byte) (*PublishResponse, error) {
	res := &PublishResponse{Raw: append(json.RawMessage(nil), body...)}
	var env struct {
		Document *Document `json:"document"`
		Version  *Version  `json:"version"`
		Data     *struct {
			Document *Document `json:"document"`
			Version  *Version  `json:"version"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &env); err == nil {
		if env.Document != nil {
			res.Document = *env.Document
		}
		if env.Version != nil {
			res.Version = *env.Version
		}
		if env.Data != nil {
			if env.Data.Document != nil {
				res.Document = *env.Data.Document
			}
			if env.Data.Version != nil {
				res.Version = *env.Data.Version
			}
		}
	}
	// If the server returned a flat version/document object without wrapping keys:
	if res.Document.ID == "" && res.Version.Version == 0 {
		_ = json.Unmarshal(body, &res.Document)
		_ = json.Unmarshal(body, &res.Version)
	}
	return res, nil
}

func unmarshalList(body []byte, dst any, keys ...string) error {
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		return nil
	}
	if trimmed[0] == '[' {
		return json.Unmarshal(trimmed, dst)
	}
	var obj map[string]json.RawMessage
	if err := json.Unmarshal(trimmed, &obj); err != nil {
		return err
	}
	for _, k := range keys {
		if raw, ok := obj[k]; ok {
			return json.Unmarshal(raw, dst)
		}
	}
	return json.Unmarshal(trimmed, dst)
}

func unmarshalObject(body []byte, dst any, keys ...string) error {
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		return nil
	}
	var obj map[string]json.RawMessage
	if err := json.Unmarshal(trimmed, &obj); err == nil {
		for _, k := range keys {
			if raw, ok := obj[k]; ok && len(bytes.TrimSpace(raw)) > 0 && bytes.TrimSpace(raw)[0] == '{' {
				return json.Unmarshal(raw, dst)
			}
		}
	}
	return json.Unmarshal(trimmed, dst)
}

func escapeQuotes(s string) string {
	return strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(s)
}
