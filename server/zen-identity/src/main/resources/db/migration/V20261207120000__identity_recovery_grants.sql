/*
 * Which sessions came from a password-recovery link, and so may set a password without naming the
 * current one (DECISIONS ADR-098).
 *
 * The identity provider does not say: a session from any emailed one-time hash carries the same
 * authentication method, a signup confirmation included. Only POST /api/v1/auth/confirm knows that
 * the hash it just spent was a recovery one, so it records that here and POST /api/v1/auth/password
 * reads it back.
 *
 * session_id is the provider session's id, which every access token of that session carries,
 * renewed ones included. A row is deleted by the password change it permits and expires by itself
 * otherwise. No user id and no address: the permission belongs to the session.
 *
 * Row-level security is here; the application role's policy is in
 * R__identity_recovery_grants_row_level_security.sql, because zen_runtime is created by a
 * repeatable migration and does not exist yet when this one runs on an empty database.
 */
CREATE TABLE IF NOT EXISTS zen_recovery_grants (
    session_id UUID PRIMARY KEY,
    expires_at TIMESTAMPTZ NOT NULL
);

ALTER TABLE zen_recovery_grants ENABLE ROW LEVEL SECURITY;
