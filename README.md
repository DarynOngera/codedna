# CODEDNA — c0dedna.com

Software, Cloud & AI for business.

A small, deliberate corporate website for CODEDNA. Static pages (Home, About, Contact,
Apps including PrometheusFC and FinAlgo, and their privacy policies) built with Astro +
Tailwind, plus one tiny Node API for the contact form.

> Status: v0.1. CODEDNA builds apps and provides artificial intelligence, cloud computing
> and IT consulting.

## Stack

| Layer | Technology |
|---|---|
| Frontend | Astro 7 (static output) · Tailwind CSS 4 · TypeScript · ~2 KB client JS |
| Backend | Node 22 (native TS) · Express 5 · express-rate-limit · Resend |
| Infra | Shared EC2 (Ubuntu 22.04) · Nginx · systemd · Let's Encrypt |

No database, no auth, no CMS, no Terraform, no containers. Contact submissions are
emailed only; nothing is stored.

```
Internet → Nginx (EC2 :80/:443)
              ├── c0dedna.com / → Astro dist/ (static)
              ├── c0dedna.com /api/ → 127.0.0.1:3000 → Resend → inbox
              └── KejaYaCapo hosts → 127.0.0.1:3001 (separate Express app)
```

## Repository layout

```
assets/        original brand source (never served)
public/        favicons, og image, robots.txt, manifest
src/
  components/  Astro components (Section, Header, ContactForm, …)
  layouts/     BaseLayout (single HTML shell)
  pages/       index, about, contact, apps/*, 404
  styles/      global.css — the entire design system (Tailwind v4 @theme)
  data/        site.ts + apps.ts — identity, services, nav and app content
server/
  src/         Express app, validation, Resend provider, config
  test/        node:test suite (23 tests)
nginx/         production Nginx config
systemd/       codedna-api.service
scripts/       brand-assets · dev · provision-ec2 · deploy
```

## Local development

Requires Node 22+ (`.nvmrc`). 

```bash
nvm install && nvm use
npm install
cp server/.env.example server/.env   # add RESEND_API_KEY + emails
npm run dev:all                      # Astro on :4321, API on :3000, /api proxied
```

Checks:

```bash
npm run check        # astro check (types + diagnostics)
npm run typecheck    # + server tsc
npm test             # server node:test suite
npm run audit:prod   # prod-deps only
```

## Design system

Strictly monochrome — black (`#0A0A0A`) on paper (`#FFFFFF`) with a single muted grey
(`#5F5F5F`) for secondary text and hairline rules. No accent colour, no gradients, no
glitter. Typography is Inter Variable (self-hosted, `wght` subset) with a system mono
stack reserved for micro-labels (`01 · CODE/DNA`). Section rhythm and the fluid type
scale live in `src/styles/global.css` — change it once and the whole site follows.

The site works with JavaScript disabled: the contact form degrades to a native POST
that the API answers with a 303 redirect.

## Contact API

`POST /api/contact` — JSON (enhanced) or urlencoded (no-JS). Behaviour:

- validation + sanitisation (trim, control-char strip, length caps, email shape)
- honeypot field; silent success to bots
- rate limit 5 / 15 min / IP (app) + 10 r/m (Nginx), body limit 16 KB
- CORS allowlist (no wildcard), generic error envelope, no PII logged
- email via Resend REST (no SDK dependency); provider is an injectable interface

Environment (`server/.env` locally, `/etc/codedna/api.env` on the server):

```
RESEND_API_KEY        # resend.com/api-keys
CONTACT_TO_EMAIL      # delivery inbox
CONTACT_FROM_EMAIL    # sender — must be a verified Resend domain
ALLOWED_ORIGINS       # comma-separated browser origins
RATE_LIMIT_WINDOW_MS  # default 900000
RATE_LIMIT_MAX        # default 5
TRUST_PROXY           # 1 behind Nginx (the reverse proxy)
```

## Deployment

The production host is the KejaYaCapo Ubuntu 22.04 EC2 instance in `us-east-1`.
Nginx serves both sites; CODEDNA's API binds to `127.0.0.1:3000` and KejaYaCapo
binds to `127.0.0.1:3001`. Only ports `80` and `443` should be public. Keep the
existing Nginx global `map` and `limit_req_zone` definitions unique. Certbot uses
the Nginx authenticator and the host's single `certbot.timer`; successful renewals
reload Nginx through a deploy hook.

Deployments run through `.github/workflows/deploy.yml` (build and test on the
runner, then deploy the static release and API). The host must be provisioned
separately first; routine deployments do not run the root provisioning script.

### One-time setup

1. **Prepare the shared host** after taking a snapshot and validating KejaYaCapo
   on Node 22. Point the `SSH_HOST` Actions secret at the shared host, then run
   the deploy workflow manually with `provision_host` checked. This installs the
   Nginx vhost but defers certificate issuance. It does not stop Nginx or replace
   an existing API env file. Routine pushes leave this option off.
2. **Point CODEDNA DNS to the shared host** after the Nginx vhost is ready:
   ```
   A  c0dedna.com      → <shared host IP>
   A  www.c0dedna.com  → <shared host IP>
   ```
3. After DNS reaches the new host, run `certbot certonly --nginx` for the
   CODEDNA apex and `www` names. If Cloudflare proxies the records, set its
   SSL/TLS mode to Full (strict) once the origin certificate is installed.
4. Keep the existing GitHub Actions secrets. Update `SSH_HOST` to the shared
   host only after cutover is approved; keep the SSH user/key and Resend secrets
   unchanged.
5. **Trigger a deploy after the host is provisioned**:
   ```bash
   gh workflow run deploy -R DarynOngera/codedna
   ```

The workflow writes `/etc/codedna/api.env` from GitHub secrets and atomically
flips a `current` symlink over timestamped releases. It verifies host setup but
does not install packages, change Node, or modify Nginx during normal deploys.

### Manual fallback

Run `scripts/provision-ec2.sh` as root only for one-time host setup. Then
`scripts/deploy.sh ubuntu@<host>` can deploy from a machine with the repo checked out.

## Security notes

- Only 80/443 exposed; HSTS, CSP, nosniff, and referrer policy set by Nginx on every
  response; HTTPS enforced with redirects.
- No secrets in the repo (`.env.example` only); real env is written by CI at deploy
  time. **Rotate any exposed tokens** — the previous `git remote` embedded a personal
  access token; push with a fresh credential.
- `npm audit` for prod deps runs in the CI build job.
- Renewal uses Nginx validation and a deploy hook that runs `nginx -t` before a
  graceful reload. Do not add a second Certbot timer on the shared host.

## Extending

New pages: add `src/pages/<name>.astro` using `BaseLayout` + `Section` +
`SectionHeading`. Shared factual data goes in `src/data/site.ts`. If copy grows
substantially, introduce an Astro content collection then — not before.
