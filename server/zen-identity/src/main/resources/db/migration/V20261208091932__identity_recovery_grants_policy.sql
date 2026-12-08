/*
 * The policy that lets the application role use zen_recovery_grants.
 *
 * The table has row-level security (V20261207120000), so that the Supabase Data API cannot write a
 * row: a row here lets a session change a password without knowing the current one. RLS with no
 * policy for the application role returns zero rows rather than raising, which here would refuse
 * every password recovery.
 *
 * Versioned, so that it runs exactly when the table exists. A repeatable also runs when a Flyway
 * target stops before the table's version, and Flyway does not run it again afterwards (DECISIONS
 * ADR-100). No FORCE, so the owner keeps bypassing RLS.
 *
 * zen_runtime is created here too, because on an empty database no repeatable has run yet.
 * R__identity_application_role.sql still owns the role and its grants.
 */
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'zen_runtime') THEN
        EXECUTE 'CREATE ROLE zen_runtime NOLOGIN';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_policies
                   WHERE tablename = 'zen_recovery_grants'
                     AND policyname = 'zen_recovery_grants_application') THEN
        EXECUTE 'CREATE POLICY zen_recovery_grants_application'
            || ' ON zen_recovery_grants FOR ALL TO zen_runtime'
            || ' USING (true) WITH CHECK (true)';
    END IF;
END $$;
