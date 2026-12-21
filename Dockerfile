# Multi-stage production build for Alexandria (Elixir/Phoenix + Svelte 5 renderer + TipTap/Yjs editor).
# Build context: repository root.

# --- Stage 1: Build Svelte 5 SSR renderer & TipTap v3 editor bundles ---
FROM node:22-bookworm-slim AS frontend

WORKDIR /src

COPY renderer/package.json renderer/package-lock.json* renderer/
RUN npm --prefix renderer ci --no-audit --no-fund

COPY editor/package.json editor/package-lock.json* editor/
RUN npm --prefix editor ci --no-audit --no-fund

COPY renderer/ renderer/
COPY editor/ editor/
COPY server/priv/static/ server/priv/static/

RUN npm --prefix renderer run build \
  && npm --prefix editor run build \
  && npm --prefix renderer prune --omit=dev

# --- Stage 2: Build Elixir release ---
FROM hexpm/elixir:1.18.3-erlang-27.3.3-debian-bookworm-20250428-slim AS builder

ENV MIX_ENV=prod

RUN apt-get update -y && apt-get install -y --no-install-recommends \
      build-essential git ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src/server

RUN mix local.hex --force && mix local.rebar --force

COPY server/mix.exs server/mix.lock ./
RUN mix deps.get --only $MIX_ENV
COPY server/config/config.exs server/config/prod.exs server/config/runtime.exs config/
RUN mix deps.compile

COPY server/priv priv/
COPY server/lib lib/
COPY spec/ /src/spec/
# Copy compiled TipTap editor static bundle into priv/static/editor
COPY --from=frontend /src/server/priv/static/editor priv/static/editor

RUN mix compile && mix release

# --- Stage 3: Minimal runtime image ---
FROM debian:bookworm-slim AS runtime

RUN apt-get update -y && apt-get install -y --no-install-recommends \
      libstdc++6 openssl libncurses6 locales ca-certificates tini \
    && rm -rf /var/lib/apt/lists/* \
    && sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen \
    && locale-gen

ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8 \
    MIX_ENV=prod \
    PHX_SERVER=true \
    PORT=4000 \
    SANDBOX_PORT=4001 \
    ALEXANDRIA_STORAGE_DIR=/data/uploads \
    ALEXANDRIA_RENDERER_CLI=/app/renderer/dist/cli.js \
    ALEXANDRIA_NODE_BIN=/usr/local/bin/node

WORKDIR /app

RUN useradd --system --home /app --shell /usr/sbin/nologin alexandria \
  && mkdir -p /data/uploads \
  && chown -R alexandria:alexandria /app /data

# Copy Node 22 runtime binary for SSR rendering (beautiful-mermaid + Svelte 5)
COPY --from=frontend /usr/local/bin/node /usr/local/bin/node
COPY --from=frontend --chown=alexandria:alexandria /src/renderer/dist /app/renderer/dist
COPY --from=frontend --chown=alexandria:alexandria /src/renderer/node_modules /app/renderer/node_modules
COPY --from=frontend --chown=alexandria:alexandria /src/renderer/package.json /app/renderer/package.json

# Copy compiled Elixir release
COPY --from=builder --chown=alexandria:alexandria /src/server/_build/prod/rel/alexandria /app

# Entrypoint: migrate DB, optionally bootstrap first admin, then start Phoenix + Sandbox
RUN printf '#!/bin/sh\nset -e\n/app/bin/alexandria eval "Alexandria.Release.migrate()"\n/app/bin/alexandria eval "Alexandria.Release.bootstrap_admin()"\nexec /app/bin/alexandria start\n' > /app/start.sh \
  && chmod +x /app/start.sh \
  && chown alexandria:alexandria /app/start.sh

USER alexandria
EXPOSE 4000 4001

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/app/start.sh"]
