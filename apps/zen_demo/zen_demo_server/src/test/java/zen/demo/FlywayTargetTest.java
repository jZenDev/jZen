package zen.demo;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.UUID;
import javax.sql.DataSource;
import org.eclipse.microprofile.config.ConfigProvider;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;

/**
 * An application tests its own versioned migration by migrating an empty database to the version
 * before it, writing rows, and migrating on. Flyway runs repeatable migrations in the first step
 * too, so no repeatable here may need an object a later version creates.
 */
@QuarkusTest
class FlywayTargetTest {

  /** The last identity version before the recovery-grant table. */
  private static final String BEFORE_RECOVERY_GRANTS = "20260804113000";

  @Inject Flyway flyway;

  @Inject DataSource dataSource;

  @Test
  void migratingInTwoStepsLeavesTheRecoveryGrantsUsableByTheApplicationRole() throws SQLException {
    String database = "flyway_target_" + UUID.randomUUID().toString().replace("-", "");
    String url;
    try (Connection owner = dataSource.getConnection();
        Statement st = owner.createStatement()) {
      url = owner.getMetaData().getURL().replaceFirst("/[^/?]+(\\?|$)", "/" + database + "$1");
      st.execute("CREATE DATABASE " + database);
    }
    String user = ConfigProvider.getConfig().getValue("quarkus.datasource.username", String.class);
    String password =
        ConfigProvider.getConfig().getValue("quarkus.datasource.password", String.class);

    try {
      migrate(url, user, password, BEFORE_RECOVERY_GRANTS);
      migrate(url, user, password, "latest");

      try (Connection connection = DriverManager.getConnection(url, user, password);
          Statement st = connection.createStatement()) {
        try (ResultSet rs =
            st.executeQuery(
                "SELECT relrowsecurity FROM pg_class"
                    + " WHERE oid = 'public.zen_recovery_grants'::regclass")) {
          assertTrue(rs.next());
          assertTrue(rs.getBoolean(1), "zen_recovery_grants has no row-level security");
        }
        try (ResultSet rs =
            st.executeQuery(
                "SELECT roles::text FROM pg_policies WHERE tablename = 'zen_recovery_grants'"
                    + " AND policyname = 'zen_recovery_grants_application'")) {
          assertTrue(rs.next(), "no application policy: every password recovery would be refused");
          assertEquals("{zen_runtime}", rs.getString(1));
        }
        try (ResultSet rs =
            st.executeQuery(
                "SELECT has_table_privilege('zen_runtime', 'public.zen_recovery_grants',"
                    + " 'SELECT, INSERT, DELETE')")) {
          assertTrue(rs.next());
          assertTrue(rs.getBoolean(1), "zen_runtime has no grant on zen_recovery_grants");
        }
      }
    } finally {
      try (Connection owner = dataSource.getConnection();
          Statement st = owner.createStatement()) {
        st.execute("DROP DATABASE " + database + " WITH (FORCE)");
      }
    }
  }

  /** The application's own Flyway configuration, pointed at the throwaway database. */
  private void migrate(String url, String user, String password, String target) {
    Flyway.configure()
        .configuration(flyway.getConfiguration())
        .dataSource(url, user, password)
        .target(target)
        .load()
        .migrate();
  }
}
