package zen.demo;

import static io.restassured.RestAssured.given;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.google.protobuf.util.JsonFormat;
import zen.identity.auth.SessionService;
import zen.identity.auth.SupabaseAuthClient;
import zen.identity.auth.RedirectTargets;
import zen.identity.auth.SupabaseSessionResponse;
import zen.identity.auth.SupabaseUnavailableException;
import zen.identity.auth.SupabaseVerifyRequest;
import zen.proto.v1.Identity;
import zen.proto.v1.AuthConfirmRequest;
import zen.proto.v1.LoginRequest;
import zen.proto.v1.RegisterRequest;
import zen.proto.v1.RestorePasswordRequest;
import zen.proto.v1.SessionExchangeRequest;
import zen.proto.v1.SetPasswordRequest;
import zen.proto.v1.ZenError;
import io.quarkus.test.InjectMock;
import io.quarkus.test.junit.QuarkusTest;
import io.restassured.response.Response;
import io.smallrye.faulttolerance.api.CircuitBreakerMaintenance;
import jakarta.ws.rs.WebApplicationException;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.eclipse.microprofile.rest.client.inject.RestClient;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/**
 * End-to-end proof of the identity surface: the same proto endpoints answer in both transport
 * modes, each token gets its own normally-named cookie, and the error path returns a
 * {@code ZenError}.
 * The {@code @RegisterRestClient SupabaseAuthClient} is mocked (real Supabase is exercised by
 * {@code zen_demo}, ROADMAP step 4); Dev Services provisions Postgres and Flyway migrates.
 */
@QuarkusTest
class AuthResourceTest {

  private static final String PROTOBUF = "application/x-protobuf";
  private static final String HEADER = "X-Zen-Transport";

  // Passwords in these requests are synthetic; this mock prevents sending them to Supabase.
  @InjectMock @RestClient SupabaseAuthClient authClient;

  /** The real bean: the tests assert against whatever this deployment actually permits. */
  @jakarta.inject.Inject RedirectTargets redirectTargets;

  @jakarta.inject.Inject CircuitBreakerMaintenance circuitBreakers;

  /**
   * The mocked client sits behind the real circuit breaker, which the whole suite shares. A test of
   * a provider outage would otherwise leave it open, and the next test to sign in would get a 500.
   */
  @AfterEach
  void closeCircuitBreakers() {
    circuitBreakers.resetAll();
  }

  /** An auto-confirm signup / login response: a session with a confirmed nested user. */
  private SupabaseSessionResponse session(String email) {
    return new SupabaseSessionResponse(
        "access-jwt",
        "refresh-jwt",
        new SupabaseSessionResponse.UserPayload(
            UUID.randomUUID().toString(), email, "authenticated", "2024-01-01T00:00:00Z", Map.of()),
        null,
        null,
        null,
        null,
        null,
        null);
  }

  /**
   * GoTrue's bare-user signup response when email confirmation is required: the user at the top
   * level, no session, {@code email_confirmed_at} null (unconfirmed).
   */
  private SupabaseSessionResponse pendingConfirmation(String email) {
    return new SupabaseSessionResponse(
        null, null, null, null, null, UUID.randomUUID().toString(), email, null, Map.of());
  }

  @Test
  void login_jsonMode_returnsIdentityAndTa4Cookies() throws Exception {
    when(authClient.token(eq("password"), any())).thenReturn(session("json@example.com"));

    LoginRequest body =
        LoginRequest.newBuilder().setEmail("json@example.com").setPassword("secret1").build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/login")
            .andReturn();

    assertEquals(200, resp.statusCode());
    assertEquals("json", resp.getHeader(HEADER));
    assertTrue(resp.getContentType().startsWith("application/json"));

    Identity.Builder parsed = Identity.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), parsed);
    assertFalse(parsed.getId().isEmpty(), "identity id should be the Supabase user id");
    assertEquals(List.of("user"), parsed.getRolesList(), "first login upserts a USER row");

    // One normally-named cookie per token; nothing packs several tokens into one.
    List<String> setCookies = resp.getHeaders().getValues("Set-Cookie");
    assertTrue(setCookies.stream().anyMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=")));
    assertTrue(setCookies.stream().anyMatch(c -> c.startsWith(SessionService.REFRESH_COOKIE + "=")));
    assertTrue(setCookies.stream().noneMatch(c -> c.contains("__session")));
    assertTrue(
        setCookies.stream().noneMatch(c -> c.contains("access-jwt|refresh-jwt")),
        "access|refresh packing must not be reintroduced");
    // The access cookie carries the bare JWT SmallRye reads via mp.jwt.token.cookie.
    assertTrue(
        setCookies.stream()
            .anyMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=access-jwt")));
  }

  @Test
  void login_protobufMode_returnsParseableBinaryIdentity() {
    when(authClient.token(eq("password"), any())).thenReturn(session("proto@example.com"));

    LoginRequest body =
        LoginRequest.newBuilder().setEmail("proto@example.com").setPassword("secret1").build();

    Response resp =
        given()
            .header(HEADER, "protobuf")
            .contentType(PROTOBUF)
            .body(body.toByteArray())
            .when()
            .post("/api/v1/auth/login")
            .andReturn();

    assertEquals(200, resp.statusCode());
    assertEquals("protobuf", resp.getHeader(HEADER));
    assertTrue(resp.getContentType().startsWith(PROTOBUF));

    Identity identity = assertDoesNotThrowParse(resp.getBody().asByteArray());
    assertFalse(identity.getId().isEmpty());
    assertEquals(List.of("user"), identity.getRolesList());
  }

  @Test
  void register_jsonMode_returnsIdentity() throws Exception {
    when(authClient.signup(any(), any())).thenReturn(session("new@example.com"));

    RegisterRequest body =
        RegisterRequest.newBuilder().setEmail("new@example.com").setPassword("secret1").build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/register")
            .andReturn();

    assertEquals(200, resp.statusCode());
    Identity.Builder parsed = Identity.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), parsed);
    assertFalse(parsed.getId().isEmpty());
    assertTrue(parsed.getEmailVerified(), "auto-confirm signup returns a verified identity");
  }

  @Test
  void register_emailConfirmationRequired_returns202AndUnverifiedIdentityWithNoSession()
      throws Exception {
    // Supabase requires email confirmation: signup creates the account but returns no session.
    when(authClient.signup(any(), any())).thenReturn(pendingConfirmation("pending@example.com"));

    RegisterRequest body =
        RegisterRequest.newBuilder()
            .setEmail("pending@example.com")
            .setPassword("secret1")
            .build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/register")
            .andReturn();

    // 202 Accepted: the account exists, but the user is not signed in until they confirm.
    assertEquals(202, resp.statusCode());
    Identity.Builder parsed = Identity.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), parsed);
    assertFalse(parsed.getId().isEmpty(), "account created, so the identity id is present");
    assertFalse(parsed.getEmailVerified(), "confirmation pending: email is not verified");

    // No session cookies: registration did not sign the user in.
    List<String> setCookies = resp.getHeaders().getValues("Set-Cookie");
    assertTrue(
        setCookies == null
            || setCookies.stream().noneMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=")),
        "no access cookie is set when email confirmation is pending");
  }

  @Test
  void register_existingEmail_returnsNeutral202AndDoesNotEnumerate() throws Exception {
    // Supabase (enumeration protection off) rejects a re-registration with an "email exists" 4xx.
    // The framework must NOT surface that: registering an existing address has to look identical to
    // a fresh registration (a 202 with no session), so a caller cannot tell that the account exists.
    when(authClient.signup(any(), any()))
        .thenThrow(
            new WebApplicationException(
                jakarta.ws.rs.core.Response.status(422)
                    .entity("{\"error_code\":\"email_exists\",\"msg\":\"A user with this email address has already been registered\"}")
                    .build()));

    RegisterRequest body =
        RegisterRequest.newBuilder().setEmail("taken@example.com").setPassword("secret1").build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/register")
            .andReturn();

    // Same shape as a genuine pending confirmation: 202, unverified identity, no session cookies.
    assertEquals(202, resp.statusCode(), "an existing email must return the neutral 202, not a 409");
    Identity.Builder parsed = Identity.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), parsed);
    assertFalse(parsed.getEmailVerified(), "confirmation-pending shape: email is not verified");

    List<String> setCookies = resp.getHeaders().getValues("Set-Cookie");
    assertTrue(
        setCookies == null
            || setCookies.stream().noneMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=")),
        "no session is issued for an existing-email registration");
    // No enumeration and no upstream leak anywhere in the response body.
    String lower = resp.getBody().asString().toLowerCase();
    assertFalse(lower.contains("already"), "must not reveal the account already exists");
    assertFalse(lower.contains("supabase"), "must not name the auth provider");
  }

  @Test
  void register_unconfiguredRedirect_isRefusedAndSendsNoEmail() throws Exception {
    // The attack this closes: a stranger registers (or triggers recovery) naming a return address
    // they control, and Supabase mails a link carrying a live session token straight to them.
    RegisterRequest body =
        RegisterRequest.newBuilder()
            .setEmail("victim@example.com")
            .setPassword("secret1")
            .setRedirectUri("https://evil.example/steal")
            .build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/register")
            .andReturn();

    assertEquals(400, resp.statusCode());
    ZenError.Builder err = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), err);
    assertEquals("invalid_redirect", err.getCode());
    // Rejected before Supabase is involved, so no email is sent and nothing is created.
    verify(authClient, never()).signup(any(), any());
    // The refused address is not echoed back into the response.
    assertFalse(resp.getBody().asString().contains("evil.example"));
  }

  @Test
  void register_noRedirect_usesTheServersOwnDefault() throws Exception {
    when(authClient.signup(any(), any())).thenReturn(session("default@example.com"));

    RegisterRequest body =
        RegisterRequest.newBuilder()
            .setEmail("default@example.com")
            .setPassword("secret1")
            .build();

    given()
        .header(HEADER, "json")
        .contentType("application/json")
        .body(JsonFormat.printer().print(body))
        .when()
        .post("/api/v1/auth/register")
        .then()
        .statusCode(200);

    // A web client names nothing and gets the configured callback — the behaviour that existed
    // before redirect targets were configurable, unchanged.
    verify(authClient).signup(any(), eq(redirectTargets.allowed().get(0)));
  }

  @Test
  void register_configuredRedirect_isPassedThrough() throws Exception {
    when(authClient.signup(any(), any())).thenReturn(session("native@example.com"));
    String configured = redirectTargets.allowed().get(0);

    RegisterRequest body =
        RegisterRequest.newBuilder()
            .setEmail("native@example.com")
            .setPassword("secret1")
            .setRedirectUri(configured)
            .build();

    given()
        .header(HEADER, "json")
        .contentType("application/json")
        .body(JsonFormat.printer().print(body))
        .when()
        .post("/api/v1/auth/register")
        .then()
        .statusCode(200);

    // Naming a permitted target explicitly is allowed: it is what a native build does, and the
    // default is a member of its own allowlist.
    verify(authClient).signup(any(), eq(configured));
  }

  @Test
  void restorePassword_unconfiguredRedirect_isRefused() throws Exception {
    // Sharper than registration: a recovery link can set a password, so a stranger's return
    // address would be an account takeover rather than a leak.
    RestorePasswordRequest body =
        RestorePasswordRequest.newBuilder()
            .setEmail("victim@example.com")
            .setRedirectUri("zen-evil://callback")
            .build();

    given()
        .header(HEADER, "json")
        .contentType("application/json")
        .body(JsonFormat.printer().print(body))
        .when()
        .post("/api/v1/auth/restore-password")
        .then()
        .statusCode(400);

    verify(authClient, never()).recover(any(), any());
  }

  @Test
  void authCallback_landsOnAppRoot() {
    // The Supabase email-confirmation link redirects here; it must not 404, it must send the
    // browser to the app so the confirmed user can sign in.
    Response resp = given().redirects().follow(false).when().get("/auth/callback").andReturn();
    assertEquals(303, resp.statusCode());
    assertEquals("/?auth=email-confirmed", resp.getHeader("Location"));
  }

  @Test
  void authCallback_forwardsNewTokenHashToTheApp() {
    Response resp =
        given()
            .redirects()
            .follow(false)
            .queryParam("token_hash", "single-use-hash")
            .queryParam("type", "recovery")
            .when()
            .get("/auth/callback")
            .andReturn();

    assertEquals(303, resp.statusCode());
    assertEquals("/?token_hash=single-use-hash&type=recovery", resp.getHeader("Location"));
    assertEquals("no-referrer", resp.getHeader("Referrer-Policy"));
    assertEquals("no-store", resp.getHeader("Cache-Control"));
  }

  @Test
  void authCallback_neverLeavesTheAppOrSplitsTheResponseForAHostileTokenHash() {
    // The token hash is attacker-chosen (it arrives on a link). Whatever it holds, the redirect
    // must stay a same-origin path "/?...", carry no raw CR/LF, and add no header of its own.
    List<String> hostile =
        List.of(
            "x\r\nSet-Cookie: pwned=1",
            "x\nSet-Cookie: pwned=1",
            "x%0d%0aSet-Cookie: pwned=1",
            "//evil.example/steal",
            "https://evil.example/steal",
            "\\\\evil.example",
            "x&type=signup&next=https://evil.example",
            "x#fragment",
            "x?y=z",
            "ünïcödé-%00-hash");
    for (String tokenHash : hostile) {
      Response resp =
          given()
              .redirects()
              .follow(false)
              .queryParam("token_hash", tokenHash)
              .queryParam("type", "signup")
              .when()
              .get("/auth/callback")
              .andReturn();

      assertEquals(303, resp.statusCode(), tokenHash);
      String location = resp.getHeader("Location");
      assertNotNull(location, tokenHash);
      assertTrue(location.startsWith("/?token_hash="), tokenHash + " -> " + location);
      assertFalse(location.startsWith("//"), tokenHash + " -> " + location);
      assertTrue(location.chars().noneMatch(c -> c < 0x21 || c > 0x7e), tokenHash + " -> " + location);
      assertTrue(
          location.endsWith("&type=signup") && location.indexOf("&type=") == location.lastIndexOf("&type="),
          "an injected type or next parameter must stay inside the encoded hash: " + location);
      assertFalse(location.contains("evil.example/") && !location.contains("%2F"), location);
      assertNull(resp.getHeader("Set-Cookie"), tokenHash);
      assertEquals("no-referrer", resp.getHeader("Referrer-Policy"), tokenHash);
    }
  }

  @Test
  void authCallback_encodesWhatItForwardsSoItRoundTripsExactly() {
    String tokenHash = "a b/c+d&e=f%g";
    Response resp =
        given()
            .redirects()
            .follow(false)
            .queryParam("token_hash", tokenHash)
            .queryParam("type", "recovery")
            .when()
            .get("/auth/callback")
            .andReturn();

    java.net.URI location = java.net.URI.create(resp.getHeader("Location"));
    assertEquals("/", location.getPath());
    assertNull(location.getHost());
    // Split on the raw query first: a '&' inside the value must have been encoded, so exactly two
    // parameters remain, and decoding the first returns the original bytes.
    String[] pairs = location.getRawQuery().split("&");
    assertEquals(2, pairs.length, location.getRawQuery());
    assertEquals(
        tokenHash,
        java.net.URLDecoder.decode(pairs[0].substring("token_hash=".length()), java.nio.charset.StandardCharsets.UTF_8));
    assertEquals("type=recovery", pairs[1]);
  }

  @Test
  void authCallback_ignoresATypeOutsideTheAllowListInsteadOfForwardingIt() {
    for (String type : List.of("magiclink", "signup\r\nX-Evil: 1", "//evil.example", "")) {
      Response resp =
          given()
              .redirects()
              .follow(false)
              .queryParam("token_hash", "single-use-hash")
              .queryParam("type", type)
              .when()
              .get("/auth/callback")
              .andReturn();

      assertEquals(303, resp.statusCode(), type);
      assertEquals("/?auth=email-confirmed", resp.getHeader("Location"), type);
      assertNull(resp.getHeader("X-Evil"), type);
    }
  }

  @Test
  void sessionCookies_refuseATokenThatCouldSplitTheResponse() {
    // The tokens are minted by Supabase, so this is defence in depth: a CR/LF or another character
    // outside a cookie value must fail the request, never reach a Set-Cookie header.
    for (String bad : List.of("jwt\r\nSet-Cookie: pwned=1", "jwt\nX-Evil: 1", "jwt;Path=/x", "jwt value")) {
      when(authClient.token(eq("password"), any()))
          .thenReturn(
              new SupabaseSessionResponse(
                  bad,
                  "refresh-jwt",
                  new SupabaseSessionResponse.UserPayload(
                      UUID.randomUUID().toString(),
                      "split@example.com",
                      "authenticated",
                      "2024-01-01T00:00:00Z",
                      Map.of()),
                  null,
                  null,
                  null,
                  null,
                  null,
                  null));

      Response resp =
          given()
              .header(HEADER, "json")
              .contentType("application/json")
              .body("{\"email\":\"split@example.com\",\"password\":\"secret1\"}")
              .when()
              .post("/api/v1/auth/login")
              .andReturn();

      assertTrue(resp.statusCode() >= 400, bad + " -> " + resp.statusCode());
      assertNull(resp.getHeader("X-Evil"), bad);
      List<String> setCookies = resp.getHeaders().getValues("Set-Cookie");
      assertTrue(
          setCookies == null || setCookies.stream().noneMatch(c -> c.contains("pwned") || c.contains("X-Evil")),
          bad);
    }
  }

  @Test
  void confirmLandingCanBeFetchedTwiceBeforeTheExplicitVerification() throws Exception {
    Response first =
        given()
            .redirects()
            .follow(false)
            .queryParam("token_hash", "single-use-hash")
            .queryParam("type", "signup")
            .queryParam("next", redirectTargets.resolve(null))
            .when()
            .get("/auth/confirm")
            .andReturn();
    Response second =
        given()
            .redirects()
            .follow(false)
            .queryParam("token_hash", "single-use-hash")
            .queryParam("type", "signup")
            .queryParam("next", redirectTargets.resolve(null))
            .when()
            .get("/auth/confirm")
            .andReturn();

    for (Response page : List.of(first, second)) {
      assertEquals(200, page.statusCode());
      assertEquals("no-referrer", page.getHeader("Referrer-Policy"));
      assertEquals("no-store", page.getHeader("Cache-Control"));
      assertTrue(page.asString().contains("Continue"));
      assertTrue(page.asString().contains("token_hash=single-use-hash"));
      assertFalse(page.asString().contains("supabase.co"));
    }
    verify(authClient, never()).verify(any());

    when(authClient.verify(any())).thenReturn(session("confirmed-by-hash@example.com"));
    Response confirmed = confirm("single-use-hash", "signup");

    assertEquals(200, confirmed.statusCode());
    Identity.Builder identity = Identity.newBuilder();
    JsonFormat.parser().merge(confirmed.getBody().asString(), identity);
    assertFalse(identity.getId().isEmpty());
    assertTrue(
        confirmed.getHeaders().getValues("Set-Cookie").stream()
            .anyMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=access-jwt")));
    verify(authClient).verify(eq(new SupabaseVerifyRequest("single-use-hash", "signup")));
  }

  @Test
  void confirmLandingRefusesAnUnlistedReturnAddressWithoutReflectingIt() {
    Response page =
        given()
            .queryParam("token_hash", "single-use-hash")
            .queryParam("type", "signup")
            .queryParam("next", "https://evil.example/steal")
            .when()
            .get("/auth/confirm")
            .andReturn();

    assertEquals(400, page.statusCode());
    assertFalse(page.asString().contains("evil.example"));
    assertEquals("no-referrer", page.getHeader("Referrer-Policy"));
    assertEquals("no-store", page.getHeader("Cache-Control"));
    verify(authClient, never()).verify(any());
  }

  @Test
  void confirm_refusesTypesOutsideTheAllowListBeforeCallingSupabase() throws Exception {
    Response resp = confirm("one-time-hash", "magiclink");

    assertEquals(400, resp.statusCode());
    ZenError.Builder error = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), error);
    assertEquals("invalid_auth_type", error.getCode());
    verify(authClient, never()).verify(any());
  }

  @Test
  void confirm_mapsTheProviderVerificationLimitTo429() throws Exception {
    when(authClient.verify(any()))
        .thenThrow(
            new WebApplicationException(
                jakarta.ws.rs.core.Response.status(429)
                    .entity("{\"error_code\":\"over_request_rate_limit\"}")
                    .build()));

    Response resp = confirm("one-time-hash", "recovery");

    assertEquals(429, resp.statusCode());
    ZenError.Builder error = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), error);
    assertEquals("rate_limited", error.getCode());
    verify(authClient).verify(any());
  }

  @Test
  void confirm_mapsOnlyARejectedOneTimeTokenToInvalidOrExpired() throws Exception {
    when(authClient.verify(any()))
        .thenThrow(
            new WebApplicationException(
                jakarta.ws.rs.core.Response.status(403)
                    .entity("{\"error_code\":\"otp_expired\",\"msg\":\"Token has expired\"}")
                    .build()));

    Response resp = confirm("spent-hash", "signup");

    assertEquals(401, resp.statusCode());
    ZenError.Builder error = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), error);
    assertEquals("invalid_or_expired", error.getCode());
    verify(authClient).verify(any());
  }

  @Test
  void confirm_doesNotCallOtherProviderErrorsAnExpiredLink() throws Exception {
    when(authClient.verify(any()))
        .thenThrow(
            new WebApplicationException(
                jakarta.ws.rs.core.Response.status(400)
                    .entity("{\"error_code\":\"validation_failed\"}")
                    .build()));

    Response resp = confirm("one-time-hash", "signup");

    assertEquals(503, resp.statusCode());
    ZenError.Builder error = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), error);
    assertEquals("service_unavailable", error.getCode());
    verify(authClient).verify(any());
  }

  @Test
  void confirm_reportsATransportFailureAs503AndDoesNotRetry() throws Exception {
    when(authClient.verify(any())).thenThrow(new RuntimeException("connection timed out"));

    Response resp = confirm("maybe-spent-hash", "recovery");

    assertEquals(503, resp.statusCode());
    ZenError.Builder error = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), error);
    assertEquals("service_unavailable", error.getCode());
    verify(authClient).verify(any());
  }

  /*
   * The refresh answers below are a contract with the client: isSessionRefused (zen_identity, Dart)
   * deletes a device's stored refresh token on exactly these 401 codes and keeps it on anything
   * else. None of them may touch the cookies, which would delete the token by another route.
   */

  @Test
  void refresh_missingToken_isRefusedAsUnauthorized() throws Exception {
    assertRefreshAnswers(refresh(null), 401, "unauthorized");
  }

  @Test
  void refresh_tokenTheProviderRefuses_isRefusedAsUnauthorized() throws Exception {
    when(authClient.token(eq("refresh_token"), any()))
        .thenThrow(providerAnswer(400, "{\"error_code\":\"refresh_token_not_found\"}"));
    assertRefreshAnswers(refresh("spent"), 401, "unauthorized");
  }

  @Test
  void refresh_tokenAnOlderProviderRefuses_isRefusedAsInvalidCredentials() throws Exception {
    when(authClient.token(eq("refresh_token"), any()))
        .thenThrow(providerAnswer(400, "{\"error\":\"invalid_grant\"}"));
    assertRefreshAnswers(refresh("spent"), 401, "invalid_credentials");
  }

  @Test
  void refresh_unconfirmedEmail_isRefusedAsEmailNotConfirmed() throws Exception {
    when(authClient.token(eq("refresh_token"), any()))
        .thenThrow(providerAnswer(400, "{\"error_code\":\"email_not_confirmed\"}"));
    assertRefreshAnswers(refresh("unconfirmed"), 401, "email_not_confirmed");
  }

  @Test
  void refresh_providerRateLimit_isNotARefusal() throws Exception {
    when(authClient.token(eq("refresh_token"), any()))
        .thenThrow(
            providerAnswer(
                429,
                "{\"error_code\":\"over_request_rate_limit\",\"msg\":\"Request rate limit reached\"}"));
    assertRefreshAnswers(refresh("good"), 429, "rate_limited");
  }

  @Test
  void refresh_providerOutage_isNotARefusal() throws Exception {
    when(authClient.token(eq("refresh_token"), any()))
        .thenThrow(new SupabaseUnavailableException(502));
    assertRefreshAnswers(refresh("good"), 503, "service_unavailable");
  }

  @Test
  void refresh_providerUnreachable_isNotARefusal() throws Exception {
    when(authClient.token(eq("refresh_token"), any()))
        .thenThrow(new RuntimeException("connection timed out"));
    assertRefreshAnswers(refresh("good"), 500, "internal_error");
  }

  private static WebApplicationException providerAnswer(int status, String body) {
    return new WebApplicationException(
        jakarta.ws.rs.core.Response.status(status).entity(body).build());
  }

  private static Response refresh(String token) {
    var request = given().header(HEADER, "json").contentType("application/json");
    if (token != null) {
      request = request.cookie(SessionService.REFRESH_COOKIE, token);
    }
    return request.when().post("/api/v1/auth/refresh").andReturn();
  }

  private static void assertRefreshAnswers(Response resp, int status, String code)
      throws Exception {
    assertEquals(status, resp.statusCode());
    ZenError.Builder error = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), error);
    assertEquals(code, error.getCode());
    assertTrue(resp.getHeaders().getValues("Set-Cookie").isEmpty());
  }

  @Test
  void sessionExchange_validLinkToken_signsInAndSetsCookies() throws Exception {
    // The tokens an email link left in the URL fragment, handed back by the client. Supabase
    // vouches for the access token; only then does a session exist.
    when(authClient.getUser("Bearer link-jwt"))
        .thenReturn(
            new SupabaseSessionResponse.UserPayload(
                UUID.randomUUID().toString(),
                "confirmed@example.com",
                "authenticated",
                "2024-01-01T00:00:00Z",
                Map.of()));

    SessionExchangeRequest body =
        SessionExchangeRequest.newBuilder()
            .setAccessToken("link-jwt")
            .setRefreshToken("link-refresh")
            .build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/session")
            .andReturn();

    assertEquals(200, resp.statusCode());
    Identity.Builder parsed = Identity.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), parsed);
    assertFalse(parsed.getId().isEmpty(), "the confirmed user gets a profile row like any login");
    assertEquals(List.of("user"), parsed.getRolesList());

    // The whole point: the token stops being a URL parameter and becomes an httpOnly cookie.
    List<String> setCookies = resp.getHeaders().getValues("Set-Cookie");
    assertTrue(
        setCookies.stream().anyMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=link-jwt")));
    assertTrue(
        setCookies.stream()
            .anyMatch(c -> c.startsWith(SessionService.REFRESH_COOKIE + "=link-refresh")));
    assertTrue(
        setCookies.stream()
            .anyMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=") && c.contains("HttpOnly")),
        "the exchanged token must not be readable by page scripts");
  }

  @Test
  void sessionExchange_rejectedToken_returns401WithNoSession() throws Exception {
    // A forged or expired token: Supabase refuses it, so no cookie is issued. This is what stops
    // the endpoint being an open door despite being @PermitAll.
    when(authClient.getUser(any())).thenThrow(new WebApplicationException(401));

    SessionExchangeRequest body =
        SessionExchangeRequest.newBuilder().setAccessToken("forged").build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/session")
            .andReturn();

    assertEquals(401, resp.statusCode());
    assertTrue(
        resp.getHeaders().getValues("Set-Cookie").stream()
            .noneMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=forged")),
        "a refused token must never reach a cookie");
    ZenError.Builder err = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), err);
    assertFalse(err.getMessage().toLowerCase().contains("supabase"));
  }

  @Test
  void sessionExchange_missingToken_returns401() throws Exception {
    SessionExchangeRequest body = SessionExchangeRequest.newBuilder().build();

    given()
        .header(HEADER, "json")
        .contentType("application/json")
        .body(JsonFormat.printer().print(body))
        .when()
        .post("/api/v1/auth/session")
        .then()
        .statusCode(401);
  }

  @Test
  void setPassword_withoutSession_is401() throws Exception {
    SetPasswordRequest body = SetPasswordRequest.newBuilder().setPassword("a-new-secret").build();

    given()
        .header(HEADER, "json")
        .contentType("application/json")
        .body(JsonFormat.printer().print(body))
        .when()
        .post("/api/v1/auth/password")
        .then()
        .statusCode(401);
  }


  @Test
  void logout_withNoSession_clearsCookiesAndCallsNothing() {
    // The HTTP contract: all three cookies are expired, whatever the caller had. The *revocation*
    // half of logout is asserted in IdentityServiceTest, for the reason that class's javadoc
    // already gives about the password change - proving it here would mean presenting a session
    // cookie, and a fabricated JWT is not a session (proactive auth rejects it before the resource
    // runs), so the test would be a statement about the fake rather than about the code.
    Response resp = given().header(HEADER, "json").when().post("/api/v1/auth/logout").andReturn();

    assertEquals(204, resp.statusCode());
    // Nothing to revoke, so nothing is asked of Supabase: a stranger cannot make the backend make
    // an outbound call just by hitting logout.
    verify(authClient, never()).logout(any(), any());
    List<String> setCookies = resp.getHeaders().getValues("Set-Cookie");
    assertTrue(
        setCookies.stream()
            .anyMatch(c -> c.startsWith(SessionService.ACCESS_COOKIE + "=") && c.contains("Max-Age=0")));
    assertTrue(
        setCookies.stream()
            .anyMatch(c -> c.startsWith(SessionService.REFRESH_COOKIE + "=") && c.contains("Max-Age=0")));
    assertTrue(
        setCookies.stream()
            .anyMatch(c -> c.startsWith(SessionService.CSRF_COOKIE + "=") && c.contains("Max-Age=0")));
  }

  @Test
  void getCurrentIdentity_anonymous_returns204() {
    given()
        .header(HEADER, "json")
        .when()
        .get("/api/v1/auth/identity")
        .then()
        .statusCode(204);
  }

  @Test
  void login_badCredentials_returnsZenError() throws Exception {
    // A Supabase 4xx with no readable body maps to a safe, generic 401 — never the provider name.
    when(authClient.token(eq("password"), any())).thenThrow(new WebApplicationException(400));

    LoginRequest body =
        LoginRequest.newBuilder().setEmail("bad@example.com").setPassword("wrong1").build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/login")
            .andReturn();

    assertEquals(401, resp.statusCode());
    ZenError.Builder err = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), err);
    assertEquals("unauthorized", err.getCode());
    assertNotNull(err.getMessage());
    // Security: the client-facing message must never leak the auth provider or a raw upstream text.
    assertFalse(err.getMessage().toLowerCase().contains("supabase"));
  }

  @Test
  void login_invalidCredentialsBody_isClassifiedAndDoesNotLeak() throws Exception {
    // A Supabase 4xx whose body identifies the cause: classify it to a specific, safe code.
    when(authClient.token(eq("password"), any()))
        .thenThrow(
            new WebApplicationException(
                jakarta.ws.rs.core.Response.status(400)
                    .entity("{\"error_code\":\"invalid_credentials\",\"msg\":\"Invalid login credentials\"}")
                    .build()));

    LoginRequest body =
        LoginRequest.newBuilder().setEmail("bad@example.com").setPassword("wrong1").build();

    Response resp =
        given()
            .header(HEADER, "json")
            .contentType("application/json")
            .body(JsonFormat.printer().print(body))
            .when()
            .post("/api/v1/auth/login")
            .andReturn();

    assertEquals(401, resp.statusCode());
    ZenError.Builder err = ZenError.newBuilder();
    JsonFormat.parser().merge(resp.getBody().asString(), err);
    assertEquals("invalid_credentials", err.getCode());
    assertFalse(err.getMessage().toLowerCase().contains("supabase"));
    assertFalse(err.getMessage().toLowerCase().contains("invalid login credentials"));
  }

  private static Identity assertDoesNotThrowParse(byte[] bytes) {
    try {
      return Identity.parseFrom(bytes);
    } catch (Exception e) {
      throw new AssertionError("response body was not parseable protobuf", e);
    }
  }

  private Response confirm(String tokenHash, String type) throws Exception {
    AuthConfirmRequest body =
        AuthConfirmRequest.newBuilder().setTokenHash(tokenHash).setType(type).build();
    return given()
        .header(HEADER, "json")
        .contentType("application/json")
        .body(JsonFormat.printer().print(body))
        .when()
        .post("/api/v1/auth/confirm")
        .andReturn();
  }
}
