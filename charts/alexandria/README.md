# Alexandria Helm Chart

Generic Kubernetes Helm chart for [Alexandria](https://github.com/phin-tech/alexandria), Apache-2.0 licensed.

## Quickstart

Create a Kubernetes Secret holding `SECRET_KEY_BASE`, `DATABASE_URL`, and optional `BOOTSTRAP_ADMIN_PASSWORD`:

```sh
kubectl create secret generic alexandria-secrets \
  --from-literal=SECRET_KEY_BASE="$(openssl rand -hex 32)" \
  --from-literal=DATABASE_URL="postgresql://alexandria:PASSWORD@postgres:5432/alexandria" \
  --from-literal=BOOTSTRAP_ADMIN_PASSWORD="CHANGE_ME_STRONG_PASSWORD"
```

Install the chart:

```sh
helm install alexandria ./charts/alexandria \
  --set image.tag=<commit-sha> \
  --set secrets.existingSecret=alexandria-secrets \
  --set config.phxHost=alexandria.example.com \
  --set config.sandboxUrl=https://alexandria-sandbox.example.com \
  --set config.bootstrapAdminEmail=admin@example.com \
  --set config.allowSignups=false \
  --set ingress.enabled=true \
  --set ingress.host=alexandria.example.com \
  --set ingress.sandboxHost=alexandria-sandbox.example.com
```

## Notes

- **Sandbox isolation:** Always expose `ingress.sandboxHost` on a **separate hostname/domain** from `ingress.host` so interactive HTML reports (Quarto, Plotly, Observable) never share cookies or origin with the main app.
- **Database migrations & bootstrap admin:** Run automatically at container start via `Alexandria.Release.migrate/0` and `Alexandria.Release.bootstrap_admin/0`.
- **Self-signups:** Disabled when `config.allowSignups=false`; admins add users at `/admin/users`.
- **MCP OAuth 2.1:** Enabled by default (`config.mcpOAuth.enabled=true`). Exposes RFC 9728/8414 discovery (`/.well-known/oauth-protected-resource`, `/.well-known/oauth-authorization-server`), Dynamic Client Registration (`/oauth/register`), PKCE `S256` consent (`/oauth/authorize`), and token exchange (`/oauth/token`). Issued tokens appear as revocable rows under `/settings/tokens`.
- **Rate limits:** Sign-in, registration, validation and diagram requests are limited per visitor. Behind a proxy, set `config.extraEnv.CLIENT_IP_HEADER` to the header it puts the visitor's address in (`cf-connecting-ip` for Cloudflare); otherwise all visitors share one limit. Only name a header the proxy overwrites. Counters are kept in memory per replica.
- **Persistence:** Uploads live at `/data/uploads` on a `5Gi` PVC by default (set `persistence.enabled=false` if using external storage).
