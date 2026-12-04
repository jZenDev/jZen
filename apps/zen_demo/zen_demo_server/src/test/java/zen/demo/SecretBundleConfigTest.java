package zen.demo;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import io.smallrye.config.EnvConfigSource;
import io.smallrye.config.PropertiesConfigSource;
import io.smallrye.config.SmallRyeConfig;
import io.smallrye.config.SmallRyeConfigBuilder;
import java.io.IOException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Proves how the application's secrets bundle (ADR-091) reaches the datasource, against the real
 * {@code application.properties} read from the classpath with the {@code prod} profile active.
 *
 * <p>The deploy mounts one Secret Manager secret as {@code /work/config/application.properties},
 * which Quarkus loads at ordinal 260: above the jar's own {@code application.properties} (250) and
 * below environment variables (300). Four claims rest on that, and a wrong one fails silently:
 *
 * <ul>
 *   <li>the file supplies {@code DB_*} and {@code APP_DB_*}, with the escaping {@code
 *       scripts/zen-secrets.py} writes;
 *   <li>the service therefore serves as {@code APP_DB_USERNAME}, the least-privilege role;
 *   <li>the migration job must not serve as {@code APP_DB_*}: empty environment overrides do NOT
 *       put it back on {@code DB_*} (SmallRye does not fall back on an empty expansion), while
 *       overrides that reference {@code ${DB_USERNAME}} and {@code ${DB_PASSWORD}} do;
 *   <li>Flyway connects as {@code DB_USERNAME} whatever {@code APP_DB_*} says.
 * </ul>
 *
 * <p>No Quarkus boot is needed, and none would show this: the question is how SmallRye resolves
 * the names, and a {@code @QuarkusTest} runs in the {@code test} profile, where these lines are not
 * even selected.
 */
class SecretBundleConfigTest {

  /** What the bundle holds, written the way the script writes it. */
  private static final String BUNDLE =
      """
      SUPABASE_KEY=sb-key
      DB_URL=jdbc:postgresql://pooler:5432/postgres
      DB_USERNAME=postgres.ref
      DB_PASSWORD=ddl\\\\pass=word # not a comment
      APP_DB_USERNAME=zen_runtime.ref
      APP_DB_PASSWORD=\\ runtime$pass
      SMTP_USERNAME=smtp-user
      SMTP_PASSWORD=smtp-pass
      ZEN_JOBS_TRIGGER_TOKEN=tok+en/==
      """;

  @TempDir Path dir;

  private SmallRyeConfig config(Map<String, String> env) throws IOException {
    Path file = dir.resolve("config").resolve("application.properties");
    Files.createDirectories(file.getParent());
    Files.writeString(file, BUNDLE, StandardCharsets.UTF_8);
    URL packaged = Thread.currentThread().getContextClassLoader().getResource("application.properties");
    assertNotNull(packaged, "the application's own application.properties is not on the classpath");
    return new SmallRyeConfigBuilder()
        .addDefaultInterceptors()
        .withProfile("prod")
        .withSources(new PropertiesConfigSource(packaged, 250))
        .withSources(new PropertiesConfigSource(file.toUri().toURL(), 260))
        .withSources(new EnvConfigSource(env, 300))
        .build();
  }

  @Test
  void theBundleFileSuppliesTheDatabaseKeysWithTheScriptsEscaping() throws IOException {
    SmallRyeConfig config = config(Map.of());
    assertEquals("ddl\\pass=word # not a comment", config.getValue("DB_PASSWORD", String.class));
    assertEquals(" runtime$pass", config.getValue("APP_DB_PASSWORD", String.class));
    assertEquals("tok+en/==", config.getValue("ZEN_JOBS_TRIGGER_TOKEN", String.class));
  }

  @Test
  void theServiceServesAsTheLeastPrivilegeRoleWhenTheBundleHoldsIt() throws IOException {
    SmallRyeConfig config = config(Map.of());
    assertEquals("zen_runtime.ref", config.getValue("quarkus.datasource.username", String.class));
    assertEquals(" runtime$pass", config.getValue("quarkus.datasource.password", String.class));
    assertEquals(
        "jdbc:postgresql://pooler:5432/postgres",
        config.getValue("quarkus.datasource.jdbc.url", String.class));
  }

  @Test
  void anEmptyOverrideDoesNotFallBackWhichIsWhyTheJobReferencesDbInstead() throws IOException {
    // The reason the migration job's APP_DB_* are references and not empty strings (ADR-091). SmallRye treats an empty value as missing when a
    // property is READ (getValue throws, an Optional is empty), but not when ${A:default} is
    // EXPANDED: an empty A wins and the default is never consulted. So APP_DB_USERNAME= on the
    // migration job leaves quarkus.datasource.username empty, which is no role at all, not DB_*.
    SmallRyeConfig config = config(Map.of("APP_DB_USERNAME", "", "APP_DB_PASSWORD", ""));
    assertEquals("", config.getConfigValue("quarkus.datasource.username").getValue());
    assertEquals("", config.getConfigValue("quarkus.datasource.password").getValue());
  }

  @Test
  void theJobsSelfReferencingOverrideKeepsItOnTheDdlRole() throws IOException {
    // The guarded behaviour: deploy:cloudrun gives the migration job APP_DB_USERNAME=${DB_USERNAME}
    // and APP_DB_PASSWORD=${DB_PASSWORD}. The expression is expanded against the file, so the role
    // is the DDL one whatever the file holds for APP_DB_*.
    SmallRyeConfig config =
        config(Map.of("APP_DB_USERNAME", "${DB_USERNAME}", "APP_DB_PASSWORD", "${DB_PASSWORD}"));
    assertEquals("postgres.ref", config.getValue("quarkus.datasource.username", String.class));
    assertEquals(
        "ddl\\pass=word # not a comment",
        config.getValue("quarkus.datasource.password", String.class));
  }

  @Test
  void flywayAlwaysConnectsAsTheDdlRole() throws IOException {
    for (Map<String, String> env :
        java.util.List.of(
            Map.<String, String>of(),
            Map.of("APP_DB_USERNAME", "${DB_USERNAME}", "APP_DB_PASSWORD", "${DB_PASSWORD}"))) {
      SmallRyeConfig config = config(env);
      assertEquals("postgres.ref", config.getValue("quarkus.flyway.username", String.class));
      assertEquals(
          "ddl\\pass=word # not a comment", config.getValue("quarkus.flyway.password", String.class));
    }
  }

  @Test
  void aNonEmptyEnvironmentVariableBeatsTheFile() throws IOException {
    SmallRyeConfig config =
        config(Map.of("APP_DB_USERNAME", "from-env", "DB_USERNAME", "ddl-from-env"));
    assertEquals("from-env", config.getValue("quarkus.datasource.username", String.class));
    assertEquals("ddl-from-env", config.getValue("quarkus.flyway.username", String.class));
  }

  @Test
  void withoutTheOptionalPairTheServiceFallsBackToTheDdlRole() throws IOException {
    Path file = dir.resolve("config").resolve("application.properties");
    Files.createDirectories(file.getParent());
    Files.writeString(file, "DB_USERNAME=postgres.ref\nDB_PASSWORD=pw\nDB_URL=jdbc:x\n");
    URL packaged = Thread.currentThread().getContextClassLoader().getResource("application.properties");
    SmallRyeConfig config =
        new SmallRyeConfigBuilder()
            .addDefaultInterceptors()
            .withProfile("prod")
            .withSources(new PropertiesConfigSource(packaged, 250))
            .withSources(new PropertiesConfigSource(file.toUri().toURL(), 260))
            .withSources(new EnvConfigSource(Map.of(), 300))
            .build();
    assertEquals("postgres.ref", config.getValue("quarkus.datasource.username", String.class));
  }
}
