/*
 * The policy that lets the application role use zen_recovery_grants.
 *
 * The table has row-level security (its V migration), so that the Supabase Data API cannot write a
 * row: a row here lets a session change a password without knowing the current one. RLS with no
 * policy for the application role returns zero rows rather than raising, which here would refuse
 * every password recovery.
 *
 * Repeatable and with no FORCE for the reasons zen-jobs' R__jobs_row_level_security.sql gives. It
 * sorts after R__identity_application_role.sql, which creates the role it names.
 */
DO $$
BEGIN
    EXECUTE 'ALTER TABLE zen_recovery_grants ENABLE ROW LEVEL SECURITY';

    IF NOT EXISTS (SELECT 1 FROM pg_policies
                   WHERE tablename = 'zen_recovery_grants'
                     AND policyname = 'zen_recovery_grants_application') THEN
        EXECUTE 'CREATE POLICY zen_recovery_grants_application'
            || ' ON zen_recovery_grants FOR ALL TO zen_runtime'
            || ' USING (true) WITH CHECK (true)';
    END IF;
END $$;
