package zen.identity.auth;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.List;
import org.junit.jupiter.api.Test;

class AuthConfirmPageTest {

  @Test
  void acceptsALogoOnlyAsAPathOnThisServer() {
    assertEquals("/icons/Icon-192.png", AuthConfirmPage.logoPath("/icons/Icon-192.png"));
    for (String refused :
        List.of(
            "https://cdn.example/logo.png",
            "//cdn.example/logo.png",
            "/\\cdn.example/logo.png",
            "/\t/cdn.example/logo.png",
            "logo.png",
            "/logo.png\"><script>")) {
      assertThrows(IllegalStateException.class, () -> AuthConfirmPage.logoPath(refused), refused);
    }
  }

  @Test
  void acceptsAnAccentOnlyAsSixHexDigits() {
    assertEquals("#0A7f3c", AuthConfirmPage.accentColour("#0A7f3c"));
    for (String refused : List.of("red", "#fff", "#000000}body{display:none")) {
      assertThrows(
          IllegalStateException.class, () -> AuthConfirmPage.accentColour(refused), refused);
    }
  }

  @Test
  void writesTheLinkInWhicheverOfBlackOrWhiteCanBeRead() {
    assertEquals("#ffffff", AuthConfirmPage.textOn("#1d4ed8"));
    assertEquals("#000000", AuthConfirmPage.textOn("#facc15"));
  }
}
