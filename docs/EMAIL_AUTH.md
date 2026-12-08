# Authentication email setup

`zen-identity` verifies signup-confirmation and password-recovery links on the application server.
The reference Go templates are [confirmation.html](../server/zen-identity/src/main/resources/email-templates/confirmation.html)
and [recovery.html](../server/zen-identity/src/main/resources/email-templates/recovery.html). Copy
each into the matching Supabase Auth email template before enabling the flow.

## The local stack

[supabase/config.toml](../supabase/config.toml) points the local stack at both templates, so
password recovery can be finished in `task run:demo`: ask for a reset, open the local mailbox
(`http://127.0.0.1:54324`), follow the link and choose **Continue**. Nothing is mailed outside the
machine. Sign-up sends no confirmation mail there (`enable_confirmations = false`).

`POST /api/v1/auth/confirm` refuses a cross-origin browser request, and the demo's web app is on
another port than its backend. Under `quarkus:dev` the demo's `%dev` profile lists that origin in
`zen.csrf.dev-confirm-origins`; no packaged jar or native image reads the property. A backend
started from its jar (`scripts/demo.sh`) therefore still refuses the link in a browser.

- The link points at `site_url`, `http://localhost:8085`, where `run:demo` serves the backend.
  `config.toml` cannot follow `ZEN_APP_PORT`; for a backend on another port, such as `run:server`
  on 8080, change the port in the link.
- Continue returns to the web client at `http://localhost:5200/`, which the demo server's `%dev`
  profile takes from `ZEN_WEB_PORT`. `AUTH_REDIRECT_URI` overrides it.
- A native build asks for `zendemo://auth-callback`, which the local stack allows; the server must
  also list it in `AUTH_REDIRECT_URIS`.
- A stack that was already running keeps its old templates until `task stop:supabase` and a new
  start.

## Configure the hosted Supabase project

1. Set the project's **Site URL** to the public application origin (scheme and host only, with no
   path or trailing slash) that should appear in both the email link and its visible text. The
   templates use `{{ .SiteURL }}` for the link to `/auth/confirm`; a wrong Site URL makes every new
   link point to the wrong host.
2. Configure an authenticated SMTP sender for the application's domain and use a transactional
   relay that does not rewrite authentication links. The sending domain, SPF/DKIM/DMARC, branding,
   and relay are application-operator choices.
3. Install the `confirmation.html` template for **Confirm signup** and `recovery.html` for
   **Reset password**. GoTrue sends one template for each type, and the signup and recovery calls
   carry no language. An application supporting multiple locales must put its language variants
   in the same template body.
4. Deploy the application with `/auth/confirm`, `/auth/callback`, and
   `POST /api/v1/auth/confirm` available **before** activating templates that point to them.
5. Hosted Supabase projects do not read this repository's `supabase/config.toml`. Apply the Site
   URL, SMTP sender, and templates to the hosted project in its dashboard or through the
   Supabase Management API. jZen does not check that those project settings match the deployed
   application.

The template uses the app-owned Site URL for the initial link and GoTrue's `{{ .RedirectTo }}` for
the final hand-off. jZen validates that return address against `auth.redirect-uri` and
`auth.redirect-uris` by exact match before sending the email. A native app's URI must be in
`AUTH_REDIRECT_URIS` and in the Supabase project's Redirect URLs. A refused URI sends no email and
is not echoed in the response.

The Continue page is a GET and does not verify or spend the token hash. The application receives
the hash only after the person continues, then posts it once to `/api/v1/auth/confirm`. A timeout
may leave the verification outcome unknown; the one-time hash is never retried.

### Name, style and translate the Continue page

Without configuration the page names no product and is written in English or Ukrainian. Set what
it should show in the application's `application.properties`:

```properties
zen.identity.confirm-page.application-name=Prudent
# A file this server serves, for example from META-INF/resources. A full URL is refused.
zen.identity.confirm-page.logo=/icons/Icon-192.png
# The Continue button, written as #rrggbb.
zen.identity.confirm-page.accent-color=#0f766e
```

The language follows the browser's `Accept-Language` over `zen.i18n.supported`. To add one jZen
does not ship, list it there and put its wording in
`src/main/resources/messages/zenAuthConfirm_<tag>.properties`, saved as UTF-8:

```properties
heading=Dalej
prompt=Przejdź dalej, aby dokończyć logowanie.
action=Dalej
incompleteLink=Ten link z wiadomości jest niepełny.
unsupportedType=Ten typ linku nie jest obsługiwany.
unavailableTarget=Ten adres powrotu jest niedostępny.
```

A supported language with no such file is shown the next language the reader accepts, or English.

A recovery link verified this way lets its session set a new password once, within 15 minutes,
without the current one. **Password recovery therefore needs the `recovery.html` template**: a
session from a `{{ .ConfirmationURL }}` link reaches the app signed in, but is asked for the
current password, because the server cannot tell what kind of link opened it.

The old `/auth/callback` fragment exchange remains available for emails already sent with
`{{ .ConfirmationURL }}`. Such a link keeps its original expiry; once those links can no longer be
used, operators may replace the old template without affecting the new flow.
