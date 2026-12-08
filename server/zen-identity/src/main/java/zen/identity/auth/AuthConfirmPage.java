package zen.identity.auth;

import io.quarkus.qute.i18n.Localized;
import io.quarkus.runtime.Startup;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.inject.Any;
import jakarta.enterprise.inject.Default;
import jakarta.enterprise.inject.Instance;
import jakarta.inject.Inject;
import java.net.URI;
import java.util.List;
import java.util.Optional;
import java.util.function.Function;
import java.util.regex.Pattern;
import org.eclipse.microprofile.config.inject.ConfigProperty;
import zen.core.i18n.ZenLocales;

/**
 * Renders the {@code /auth/confirm} landing page: the application's name, logo and accent colour
 * around wording in the reader's language.
 *
 * <p>The page is one self-contained document with no script. Nothing in it may come from another
 * origin, which is why the logo is only accepted as a path on this server. The branding is checked
 * at startup, so a wrong value stops the application rather than reaching a person's mail link.
 */
@Startup
@ApplicationScoped
public class AuthConfirmPage {

  private static final String DEFAULT_ACCENT = "#1d4ed8";
  private static final Pattern ACCENT = Pattern.compile("#[0-9a-fA-F]{6}");

  // A path on this origin only. "//host" is another origin, and browsers read "\" as "/" and drop
  // tabs and newlines, so the accepted characters are listed rather than the refused ones.
  private static final Pattern LOGO = Pattern.compile("/(?!/)[A-Za-z0-9._~/-]+");

  private static final String STYLE =
      ":root{color-scheme:light dark}"
          + "body{margin:0;box-sizing:border-box;min-height:100vh;display:flex;align-items:center;"
          + "justify-content:center;padding:1rem;font-family:system-ui,-apple-system,sans-serif;"
          + "line-height:1.5;background:#f4f4f5;color:#18181b}"
          + "main{box-sizing:border-box;width:100%;max-width:24rem;padding:2rem 1.5rem;"
          + "border-radius:.75rem;background:#fff;text-align:center;overflow-wrap:anywhere}"
          + "img{max-width:8rem;max-height:4rem}"
          + ".app{margin:.5rem 0 0;font-weight:600}"
          + "h1{font-size:1.5rem}"
          + ".continue{display:inline-block;padding:.75rem 2rem;border-radius:.5rem;"
          + "font-weight:600;text-decoration:none}"
          + ".continue:focus-visible{outline:3px solid #18181b;outline-offset:2px}"
          + "@media (prefers-color-scheme:dark){body{background:#18181b;color:#f4f4f5}"
          + "main{background:#27272a}.continue:focus-visible{outline-color:#f4f4f5}}";

  private final Instance<AuthConfirmMessages> bundles;
  private final List<String> supported;
  private final Optional<String> applicationName;
  private final Optional<String> logo;
  private final String accent;

  @Inject
  public AuthConfirmPage(
      @Any Instance<AuthConfirmMessages> bundles,
      @ConfigProperty(name = "zen.i18n.supported") Optional<List<String>> supported,
      @ConfigProperty(name = "zen.identity.confirm-page.application-name")
          Optional<String> applicationName,
      @ConfigProperty(name = "zen.identity.confirm-page.logo") Optional<String> logo,
      @ConfigProperty(name = "zen.identity.confirm-page.accent-color")
          Optional<String> accentColor) {
    this.bundles = bundles;
    this.supported = supported.filter(set -> !set.isEmpty()).orElse(ZenLocales.SHIPPED);
    this.applicationName = applicationName.map(String::trim).filter(name -> !name.isEmpty());
    this.logo = logo.map(String::trim).filter(path -> !path.isEmpty()).map(AuthConfirmPage::logoPath);
    this.accent =
        accentColor
            .map(String::trim)
            .filter(colour -> !colour.isEmpty())
            .map(AuthConfirmPage::accentColour)
            .orElse(DEFAULT_ACCENT);
  }

  /**
   * The page in the first language of {@code acceptLanguage} that the application supports and has
   * wording for, English otherwise.
   *
   * @param acceptLanguage the request header, may be null
   * @param message picks the sentence to show
   * @param continueUri the link's target, or null for a page with no link
   */
  String render(
      String acceptLanguage,
      Function<AuthConfirmMessages, String> message,
      URI continueUri) {
    // A supported language with no wording is left out here, so the next language the reader
    // accepts still gets its turn and the page never declares a language it is not written in.
    List<String> worded = supported.stream().filter(this::hasWording).toList();
    String language = ZenLocales.fromAcceptLanguage(acceptLanguage, worded);
    AuthConfirmMessages messages = messages(language);

    String heading = escapeHtml(messages.heading());
    String title =
        applicationName.map(name -> heading + " · " + escapeHtml(name)).orElse(heading);
    String image =
        logo.map(path -> "<img src=\"" + path + "\" alt=\"\">").orElse("");
    String name =
        applicationName
            .map(value -> "<p class=\"app\">" + escapeHtml(value) + "</p>")
            .orElse("");
    String action =
        continueUri == null
            ? ""
            : "<a class=\"continue\" href=\""
                + escapeHtml(continueUri.toASCIIString())
                + "\">"
                + escapeHtml(messages.action())
                + "</a>";
    return "<!doctype html><html lang=\""
        + escapeHtml(language)
        + "\"><head><meta charset=\"utf-8\">"
        + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        + "<title>"
        + title
        + "</title><style>"
        + STYLE
        + ".continue{background:"
        + accent
        + ";color:"
        + textOn(accent)
        + "}</style></head><body><main>"
        + image
        + name
        + "<h1>"
        + heading
        + "</h1><p>"
        + escapeHtml(message.apply(messages))
        + "</p>"
        + action
        + "</main></body></html>";
  }

  private boolean hasWording(String language) {
    return ZenLocales.FALLBACK.equals(language)
        || bundles.select(Localized.Literal.of(language)).isResolvable();
  }

  private AuthConfirmMessages messages(String language) {
    // The English bundle is the interface itself and carries no @Localized qualifier.
    return ZenLocales.FALLBACK.equals(language)
        ? bundles.select(Default.Literal.INSTANCE).get()
        : bundles.select(Localized.Literal.of(language)).get();
  }

  static String logoPath(String path) {
    if (!LOGO.matcher(path).matches()) {
      throw new IllegalStateException(
          "zen.identity.confirm-page.logo must be a path on this server, such as /logo.png");
    }
    return path;
  }

  static String accentColour(String colour) {
    if (!ACCENT.matcher(colour).matches()) {
      throw new IllegalStateException(
          "zen.identity.confirm-page.accent-color must be a colour written as #rrggbb");
    }
    return colour;
  }

  /** Black or white, whichever contrasts more with {@code background} (WCAG relative luminance). */
  static String textOn(String background) {
    double luminance =
        0.2126 * channel(background, 1)
            + 0.7152 * channel(background, 3)
            + 0.0722 * channel(background, 5);
    double withWhite = 1.05 / (luminance + 0.05);
    double withBlack = (luminance + 0.05) / 0.05;
    return withWhite >= withBlack ? "#ffffff" : "#000000";
  }

  private static double channel(String colour, int offset) {
    double value = Integer.parseInt(colour.substring(offset, offset + 2), 16) / 255.0;
    return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4);
  }

  private static String escapeHtml(String value) {
    return value
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
        .replace("'", "&#39;");
  }
}
