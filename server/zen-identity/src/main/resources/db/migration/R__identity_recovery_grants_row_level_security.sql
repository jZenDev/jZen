/*
 * Does nothing. The policy for zen_recovery_grants is in
 * V20261208091932__identity_recovery_grants_policy.sql (DECISIONS ADR-100).
 *
 * The file stays because databases have recorded it as applied: without it Flyway reports an
 * applied migration that the image does not carry, and the migrate job refuses to deploy.
 */
DO $$
BEGIN
END $$;
