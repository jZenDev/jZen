package zen.identity.auth;

import jakarta.annotation.security.PermitAll;
import jakarta.inject.Inject;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.QueryParam;
import jakarta.ws.rs.core.Context;
import jakarta.ws.rs.core.HttpHeaders;
import jakarta.ws.rs.core.Response;
import jakarta.ws.rs.core.UriBuilder;
import java.net.URI;
import java.util.function.Function;
import zen.identity.AuthException;

/**
 * Safe landing page used by the confirmation and recovery email templates.
 *
 * <p>The email scanner and link preview fetch this GET. It only validates the requested return
 * target and renders a Continue link; the one-time hash is not sent to GoTrue here. Following
 * Continue opens the app with the hash in its query, and the app submits it to
 * {@code POST /api/v1/auth/confirm} after an explicit user action.
 *
 * <p>What the page looks like and says is {@link AuthConfirmPage}'s.
 */
@Path("/auth/confirm")
public class AuthConfirmResource {

  private static final String REFERRER_POLICY = "Referrer-Policy";
  private static final String CACHE_CONTROL = "Cache-Control";
  private static final String NO_STORE = "no-store";
  private static final String NO_REFERRER = "no-referrer";
  private static final int MAX_TOKEN_HASH_LENGTH = 512;

  private final RedirectTargets redirectTargets;
  private final AuthConfirmPage landingPage;

  @Inject
  public AuthConfirmResource(RedirectTargets redirectTargets, AuthConfirmPage landingPage) {
    this.redirectTargets = redirectTargets;
    this.landingPage = landingPage;
  }

  @GET
  @PermitAll
  public Response landing(
      @QueryParam("token_hash") String tokenHash,
      @QueryParam("type") String type,
      @QueryParam("next") String requestedTarget,
      @Context HttpHeaders headers) {
    // Read from the context rather than a @HeaderParam, which would put the header in the
    // published contract: it is the browser's own, not something an API client chooses here.
    String languages = headers.getHeaderString(HttpHeaders.ACCEPT_LANGUAGE);
    if (tokenHash == null || tokenHash.isBlank() || tokenHash.length() > MAX_TOKEN_HASH_LENGTH) {
      return page(
          Response.Status.BAD_REQUEST, languages, AuthConfirmMessages::incompleteLink, null);
    }
    if (!"signup".equals(type) && !"recovery".equals(type)) {
      return page(
          Response.Status.BAD_REQUEST, languages, AuthConfirmMessages::unsupportedType, null);
    }

    final String target;
    try {
      target = redirectTargets.resolve(requestedTarget);
    } catch (AuthException refusedTarget) {
      // Do not reflect an untrusted return address into HTML, logs, or a Location header.
      return page(
          Response.Status.BAD_REQUEST, languages, AuthConfirmMessages::unavailableTarget, null);
    }

    URI continueUri =
        UriBuilder.fromUri(target)
            .queryParam("token_hash", tokenHash)
            .queryParam("type", type)
            .build();
    return page(Response.Status.OK, languages, AuthConfirmMessages::prompt, continueUri);
  }

  private Response page(
      Response.Status status,
      String languages,
      Function<AuthConfirmMessages, String> message,
      URI continueUri) {
    return Response.status(status)
        .type("text/html; charset=UTF-8")
        .header(REFERRER_POLICY, NO_REFERRER)
        .header(CACHE_CONTROL, NO_STORE)
        .header("X-Content-Type-Options", "nosniff")
        .entity(landingPage.render(languages, message, continueUri))
        .build();
  }
}
