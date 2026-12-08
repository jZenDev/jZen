package zen.demo;

import static io.restassured.RestAssured.given;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.TestProfile;
import io.restassured.response.Response;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * An application names and styles the {@code /auth/confirm} page and gives it a language jZen does
 * not ship ({@code messages/zenAuthConfirm_pl.properties}), by configuration and that file alone.
 */
@QuarkusTest
@TestProfile(BrandedConfirmPageTest.BrandedPolishApp.class)
class BrandedConfirmPageTest {

  public static class BrandedPolishApp implements QuarkusTestProfile {
    @Override
    public Map<String, String> getConfigOverrides() {
      return Map.of(
          "zen.i18n.supported", "en,uk,pl",
          "zen.identity.confirm-page.application-name", "Prudent <Demo>",
          "zen.identity.confirm-page.logo", "/favicon.png",
          "zen.identity.confirm-page.accent-color", "#facc15");
    }
  }

  private static Response page(String acceptLanguage) {
    return given()
        .header("Accept-Language", acceptLanguage)
        .queryParam("token_hash", "single-use-hash")
        .queryParam("type", "signup")
        .when()
        .get("/auth/confirm")
        .andReturn();
  }

  @Test
  void showsTheNameAndTheApplicationsOwnLanguage() {
    Response page = page("pl-PL,pl;q=0.9,en;q=0.8");
    String html = page.asString();

    assertEquals(200, page.statusCode());
    assertTrue(html.contains("<html lang=\"pl\">"), html);
    assertTrue(html.contains("Prudent &lt;Demo&gt;"), html);
    assertTrue(html.contains("Przejdź dalej, aby dokończyć logowanie."), html);
    assertTrue(html.contains("<img src=\"/favicon.png\" alt=\"\">"), html);
    assertTrue(html.contains(".continue{background:#facc15;color:#000000}"), html);
    assertFalse(html.contains("<script"), html);
    assertEquals("no-store", page.getHeader("Cache-Control"));
    assertEquals("no-referrer", page.getHeader("Referrer-Policy"));
    assertEquals("nosniff", page.getHeader("X-Content-Type-Options"));
  }

  @Test
  void fallsBackToEnglishForALanguageTheApplicationDoesNotSupport() {
    String html = page("de-DE").asString();

    assertTrue(html.contains("<html lang=\"en\">"), html);
    assertTrue(html.contains("Continue to finish signing in."), html);
  }
}
