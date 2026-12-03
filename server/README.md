# SpaceShip Organization Model Gateway

FastAPI service that centrally stores model-provider credentials (Fernet encrypted at rest), exposes models to SpaceShip clients, proxies OpenAI-compatible / Anthropic / Gemini requests, and records aggregate usage metadata. It does not persist prompts or completions.

## Deploy with Docker Compose

1. Copy `.env.example` to `.env` on the server.
2. Generate `SPACESHIP_MASTER_KEY` with `python -c 'from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())'` and generate long random admin/member tokens with `python -c 'import secrets; print(secrets.token_urlsafe(48))'`.
3. Set a strong `SPACESHIP_ADMIN_TOKEN`; make a separate token for each member and list them comma-separated in `SPACESHIP_MEMBER_TOKENS`. Back up the master key securely: encrypted API keys cannot be recovered without it.
4. Run `docker compose up -d --build`. Put an HTTPS reverse proxy in front of port 8000. Do not expose the HTTP port directly to the public internet.
5. In SpaceShip → Settings → Models, enter the HTTPS URL and a member or admin token. Use the admin token in Model Management to add providers and keys.

The built-in app uses a single bearer token, not a user directory or SSO. Rotate tokens by changing environment values and restarting the service. Use a private host and restrict network access. API URLs are administrator-controlled; only trusted admins should be able to add providers.

## Endpoints

- `GET /health` (public liveness)
- `GET /api/models` (member or admin)
- `POST /api/admin/providers`, `DELETE /api/admin/providers/{id}`
- `POST /api/admin/models/default`, `POST /api/admin/providers/{id}/test`
- `POST /api/chat/completions` (member or admin)
- `GET /api/admin/usage` (admin; aggregated counts/character fallback and timestamps, no message text)

This is an initial deployable gateway. It does not yet include SSO, team/workspace membership, per-user quotas, billing, audit-log retention controls, or a web-based admin console.
