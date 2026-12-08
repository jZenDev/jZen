package zen.demo;

import static io.restassured.RestAssured.given;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import io.quarkus.test.junit.QuarkusTest;
import org.junit.jupiter.api.Test;

/** The {@code /auth/confirm} page of an application that configures nothing about it. */
@QuarkusTest
class DefaultConfirmPageTest {

  private static String page(String acceptLanguage, String type) {
    return given()
        .header("Accept-Language", acceptLanguage)
        .queryParam("token_hash", "single-use-hash")
        .queryParam("type", type)
        .when()
        .get("/auth/confirm")
        .asString();
  }

  @Test
  void isInEnglishWithNoNameAndLoadsNothing() {
    // pl has a messages file on the test classpath, but this application does not support it.
    String html = page("pl", "signup");

    assertTrue(html.contains("<html lang=\"en\">"), html);
    assertTrue(html.contains("<title>Continue</title>"), html);
    assertTrue(html.contains("Continue to finish signing in."), html);
    assertFalse(html.contains("<img"), html);
    assertFalse(html.contains("class=\"app\""), html);
    assertFalse(html.contains("<script"), html);
    assertFalse(html.contains("<link"), html);
    assertFalse(html.contains("url("), html);
    assertFalse(html.contains("@import"), html);
  }

  @Test
  void followsAcceptLanguageForTheLocalesJZenShips() {
    String html = page("uk-UA", "signup");

    assertTrue(html.contains("<html lang=\"uk\">"), html);
    assertTrue(html.contains("Продовжіть, щоб завершити вхід."), html);
  }

  @Test
  void refusesALinkInTheReadersLanguageToo() {
    String html = page("uk", "magiclink");

    assertTrue(html.contains("Цей тип посилання з листа не підтримується."), html);
    assertFalse(html.contains("<a "), html);
  }
}
