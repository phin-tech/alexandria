package client

import (
	"encoding/json"
	"fmt"
	"strings"
)

// ValidationError matches a structured validation error returned by the server.
type ValidationError struct {
	Path    string `json:"path,omitempty"`
	Line    int    `json:"line,omitempty"`
	Code    string `json:"code,omitempty"`
	Message string `json:"message"`
}

func (e ValidationError) String() string {
	var parts []string
	if e.Line > 0 {
		parts = append(parts, fmt.Sprintf("line %d", e.Line))
	}
	if e.Path != "" {
		parts = append(parts, e.Path)
	}
	if len(parts) > 0 {
		return fmt.Sprintf("%s: %s", strings.Join(parts, " "), e.Message)
	}
	return e.Message
}

// APIError represents a non-2xx HTTP response from the Alexandria server.
type APIError struct {
	StatusCode int
	Message    string
	Errors     []ValidationError
	Body       string
}

func (e *APIError) Error() string {
	if e.Message != "" {
		if len(e.Errors) > 0 {
			return fmt.Sprintf("HTTP %d: %s (%d validation errors)", e.StatusCode, e.Message, len(e.Errors))
		}
		return fmt.Sprintf("HTTP %d: %s", e.StatusCode, e.Message)
	}
	if len(e.Errors) > 0 {
		return fmt.Sprintf("HTTP %d: %s", e.StatusCode, e.Errors[0].String())
	}
	return fmt.Sprintf("HTTP %d: %s", e.StatusCode, strings.TrimSpace(e.Body))
}

// HealthResponse is returned by GET /api/v1/health.
type HealthResponse struct {
	Status  string `json:"status"`
	Version string `json:"version,omitempty"`
	Raw     json.RawMessage
}

// RegisterRequest is the payload for POST /api/v1/auth/register.
type RegisterRequest struct {
	Email    string `json:"email"`
	Name     string `json:"name,omitempty"`
	Password string `json:"password"`
}

// CreateTokenRequest is the payload for POST /api/v1/auth/tokens.
type CreateTokenRequest struct {
	Email    string `json:"email"`
	Password string `json:"password"`
	Name     string `json:"name,omitempty"`
}

// User represents a local user returned in auth responses.
type User struct {
	ID    string `json:"id"`
	Email string `json:"email"`
	Name  string `json:"name,omitempty"`
}

// TokenInfo describes an API token without exposing plaintext secrets.
type TokenInfo struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Prefix     string `json:"prefix,omitempty"`
	CreatedAt  string `json:"created_at,omitempty"`
	LastUsedAt string `json:"last_used_at,omitempty"`
	ExpiresAt  string `json:"expires_at,omitempty"`
	RevokedAt  string `json:"revoked_at,omitempty"`
}

// AuthResponse is returned by register and token creation endpoints.
type AuthResponse struct {
	Token     string     `json:"token"`
	TokenMeta *TokenInfo `json:"token_info,omitempty"`
	User      *User      `json:"user,omitempty"`
}

// ValidateResponse holds the result of POST /api/v1/validate (HTTP 200 or 422).
type ValidateResponse struct {
	StatusCode int               `json:"status_code"`
	Valid      bool              `json:"valid"`
	Errors     []ValidationError `json:"errors,omitempty"`
	Summary    json.RawMessage   `json:"summary,omitempty"`
	AST        json.RawMessage   `json:"ast,omitempty"`
	Raw        json.RawMessage   `json:"-"`
}

// ListDocumentsOptions specifies query filters for GET /api/v1/documents.
type ListDocumentsOptions struct {
	Query      string
	Tag        string
	Visibility string
}

// Version represents metadata for a single immutable published version.
type Version struct {
	ID          string          `json:"id,omitempty"`
	DocumentID  string          `json:"document_id,omitempty"`
	Version     int             `json:"version"`
	Title       string          `json:"title,omitempty"`
	Subtitle    string          `json:"subtitle,omitempty"`
	Summary     string          `json:"summary,omitempty"`
	Tags        []string        `json:"tags,omitempty"`
	Status      string          `json:"status,omitempty"`
	SourceHash  string          `json:"source_hash,omitempty"`
	ContentHash string          `json:"content_hash,omitempty"`
	PublishedAt string          `json:"published_at,omitempty"`
	CreatedAt   string          `json:"created_at,omitempty"`
	InsertedAt  string          `json:"inserted_at,omitempty"`
	PublishedBy string          `json:"published_by,omitempty"`
	Provenance  json.RawMessage `json:"provenance,omitempty"`
	Assets      []string        `json:"assets,omitempty"`
}

// EffectiveTimestamp returns the best available timestamp string for a version.
func (v Version) EffectiveTimestamp() string {
	for _, ts := range []string{v.PublishedAt, v.CreatedAt, v.InsertedAt} {
		if ts != "" {
			return ts
		}
	}
	return ""
}

// Document represents a document summary or full metadata record.
type Document struct {
	ID            string   `json:"id"`
	Slug          string   `json:"slug,omitempty"`
	Title         string   `json:"title,omitempty"`
	Subtitle      string   `json:"subtitle,omitempty"`
	Summary       string   `json:"summary,omitempty"`
	Visibility    string   `json:"visibility"`
	Tags          []string `json:"tags,omitempty"`
	OwnerID       string   `json:"owner_id,omitempty"`
	OwnerEmail    string   `json:"owner_email,omitempty"`
	LatestVersion int      `json:"latest_version,omitempty"`
	Latest        *Version `json:"latest,omitempty"`
	UpdatedAt     string   `json:"updated_at,omitempty"`
	CreatedAt     string   `json:"created_at,omitempty"`
	InsertedAt    string   `json:"inserted_at,omitempty"`
}

// EffectiveVersion returns the numeric latest version.
func (d Document) EffectiveVersion() int {
	if d.Latest != nil && d.Latest.Version > 0 {
		return d.Latest.Version
	}
	return d.LatestVersion
}

// EffectiveUpdated returns the best available updated timestamp.
func (d Document) EffectiveUpdated() string {
	for _, ts := range []string{d.UpdatedAt, d.CreatedAt, d.InsertedAt} {
		if ts != "" {
			return ts
		}
	}
	if d.Latest != nil {
		return d.Latest.EffectiveTimestamp()
	}
	return ""
}

// AssetUpload represents a binary asset attached when publishing a document/version.
type AssetUpload struct {
	Name        string
	ContentType string
	Data        []byte
}

// PublishRequest is used for both creating a new document and publishing a new version.
type PublishRequest struct {
	XML        string
	Visibility string
	Slug       string
	Provenance json.RawMessage
	Context    json.RawMessage
	Assets     []AssetUpload
}

// PublishResponse holds the created/updated document and published version metadata.
type PublishResponse struct {
	Document Document        `json:"document"`
	Version  Version         `json:"version"`
	Raw      json.RawMessage `json:"-"`
}

// AssetResponse contains raw asset bytes and content type.
type AssetResponse struct {
	Data        []byte
	ContentType string
}
