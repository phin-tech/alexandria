set shell := ["bash", "-euo", "pipefail", "-c"]

# List available recipes
default:
    @just --list

# Bring up Postgres, build renderer, editor & CLI if needed, migrate DB, and start Phoenix
up: db
    @if [ ! -d renderer/node_modules ]; then (cd renderer && npm install); fi
    @if [ ! -f renderer/dist/cli.js ]; then (cd renderer && npm run build); fi
    @if [ ! -d editor/node_modules ]; then (cd editor && npm install); fi
    @if [ ! -f server/priv/static/editor/alexandria-editor.js ]; then (cd editor && npm run build); fi
    @if [ ! -f cli/bin/alexandria ]; then (cd cli && go build -o bin/alexandria ./cmd/alexandria); fi
    @if [ ! -d server/deps ]; then (cd server && mix deps.get); fi
    cd server && mix ecto.setup
    @echo ""
    @echo "Alexandria is starting on http://localhost:4000"
    @echo "  Web UI: http://localhost:4000"
    @echo "  API v1: http://localhost:4000/api/v1/health"
    @echo "  MCP:    http://localhost:4000/mcp"
    @echo ""
    cd server && mix phx.server

# Start PostgreSQL via Docker Compose and wait until ready
db:
    @if ! docker info >/dev/null 2>&1; then \
        echo "Error: Docker is not running. Start Docker Desktop (or OrbStack/Colima) and re-run 'just up'." >&2; \
        exit 1; \
    fi
    docker compose up -d --wait

# Stop PostgreSQL container
down:
    docker compose down

# Install dependencies and build renderer, editor + CLI
setup:
    cd renderer && npm install && npm run build
    cd editor && npm install && npm run build
    cd cli && go build -o bin/alexandria ./cmd/alexandria
    cd server && mix deps.get

# Rebuild renderer, editor and CLI
build:
    cd renderer && npm run typecheck && npm run build
    cd editor && npm run typecheck && npm run build
    cd cli && go build -o bin/alexandria ./cmd/alexandria

# Create and migrate database
migrate:
    cd server && mix ecto.setup

# Start only the Phoenix server (assumes Postgres is already running)
server:
    cd server && mix phx.server

# Run fast test suites (no Postgres required)
test:
    cd renderer && npm test
    cd editor && npm test
    cd cli && go test ./...
    cd server && mix test --exclude db

# Start Postgres and run full test suites including DB-backed tests
test-all: db
    cd renderer && npm test
    cd editor && npm test
    cd cli && go test ./...
    cd server && MIX_ENV=test mix test.db
