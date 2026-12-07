package zen.identity;

import zen.identity.auth.PasswordRecoverRequest;
import zen.identity.auth.RecoveryGrants;
import zen.identity.auth.RedirectTargets;
import zen.identity.auth.SupabaseAuthClient;
import zen.identity.auth.SupabaseSessionResponse;
import zen.identity.auth.SupabaseSignupRequest;
import zen.identity.auth.SupabaseTokenRequest;
import zen.identity.auth.SupabaseUnavailableException;
import zen.identity.auth.SupabaseVerifyRequest;
import zen.identity.auth.UserUpdateRequest;
import zen.identity.event.UserRegistered;
import zen.identity.security.RoleAugmentor;
import zen.identity.user.User;
import zen.identity.user.UserStore;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.quarkus.security.identity.SecurityIdentity;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.event.Event;
import jakarta.inject.Inject;
import jakarta.ws.rs.WebApplicationException;
import java.time.OffsetDateTime;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import org.eclipse.microprofile.rest.client.inject.RestClient;
import org.jboss.logging.Logger;

/**
 * Orchestrates the identity flows over Supabase Auth: call Supabase, reconcile the local
 * {@code users} row,
 * hand the resulting session back to {@code AuthResource} to set cookies and map to proto.
 *
 * <p>The outbound Supabase call runs outside any DB transaction; the local upsert is a
 * separate transactional bean ({@link UserStore}) so a network call never holds a DB lock.
 */
@ApplicationScoped
public class IdentityService {

  private static final Logger LOG = Logger.getLogger(IdentityService.class);

  /**
   * GoTrue logout scope. {@code local} revokes the presented session only; {@code global} revokes
   * every session the user holds anywhere.
   *
   * <p>Local, because that is what a sign-out button means. A user ending a session on one device
   * does not expect their phone to be signed out too, and a framework that made every logout a
   * global one would be making a product decision on the application's behalf. "Sign out
   * everywhere" is a separate, deliberate action.
   *
   * <p>{@code global} has a second caller now: {@link #setPassword}. Changing a password is a
   * compromised-credential response as much as it is a preference change, and requiring the
   * current password to do it (DECISIONS ADR-050) is worthless containment if every session that
   * password already opened elsewhere is left running.
   */
  private static final String LOGOUT_SCOPE_LOCAL = "local";

  private static final String LOGOUT_SCOPE_GLOBAL = "global";

  private final SupabaseAuthClient authClient;
  private final UserStore userStore;
  private final Event<UserRegistered> registrations;
  private final RedirectTargets redirectTargets;
  private final RecoveryGrants recoveryGrants;

  /**
   * The caller's identity, for {@link #currentUser(UUID)} to read the row authentication already
   * loaded. A request-scoped proxy, so it is the current request's identity and nothing outlives
   * the request.
   */
  private final SecurityIdentity securityIdentity;

  @Inject
  public IdentityService(
      @RestClient SupabaseAuthClient authClient,
      UserStore userStore,
      Event<UserRegistered> registrations,
      RedirectTargets redirectTargets,
      RecoveryGrants recoveryGrants,
      SecurityIdentity securityIdentity) {
    this.authClient = authClient;
    this.userStore = userStore;
    this.registrations = registrations;
    this.redirectTargets = redirectTargets;
    this.recoveryGrants = recoveryGrants;
    this.securityIdentity = securityIdentity;
  }

  /** The tokens plus the reconciled local user, returned from every session-issuing flow. */
  public record Session(String accessToken, String refreshToken, User user) {}

  /** Email/password login. Throws {@link AuthException} (401) on rejected credentials. */
  public Session login(String email, String password) {
    SupabaseSessionResponse response =
        call(() -> authClient.token("password", new SupabaseTokenRequest(email, password, null, null, null)));
    return toSession(response);
  }

  /**
   * Registration. Depending on Supabase email-confirmation settings the response may carry no
   * session; the local user row is still created so the profile exists once confirmed.
   *
   * <p>{@code requestedRedirectUri} is where the confirmation link should return the user. It is
   * resolved through {@link RedirectTargets} before it goes anywhere near Supabase — blank means
   * the server's own default, and anything else must be a configured target. The check happens
   * first, so a rejected value never causes an email to be sent at all.
   *
   * <p>{@code preferredLanguage} is the raw tag of the registering request; it seeds
   * {@code users.language}, which is from then on the only locale source the framework has for
   * this user outside a request (localized email).
   *
   * <p>A {@link UserRegistered} event is fired asynchronously once the profile row is committed -
   * {@link UserStore#upsertOnLogin} is a transactional bean, so its transaction has already closed
   * when it returns. Applications observe the event to greet the user; nothing they do there can
   * fail or delay this method.
   */
  public Session register(
      String email, String password, String preferredLanguage, String requestedRedirectUri) {
    String redirectUri = redirectTargets.resolve(requestedRedirectUri);
    SupabaseSessionResponse response;
    try {
      response =
          authClient.signup(new SupabaseSignupRequest(email, password, null), redirectUri);
    } catch (WebApplicationException e) {
      AuthException classified = classifySupabaseError(e);
      /*
       * No user enumeration on registration: an email that already exists must be indistinguishable
       * from a brand-new one. Surfacing "an account with this email already exists" would confirm a
       * registered address to an attacker (an enumeration oracle) and can leak a real email to a
       * spammer. So instead of throwing email_taken, return the same no-session outcome a genuine
       * pending confirmation produces - AuthResource renders both as the identical 202 "check your
       * email" response. Supabase's own enumeration protection normally returns 200 here (making
       * this branch unreachable), so this is defense-in-depth for a project that has it turned off.
       */
      if ("email_taken".equals(classified.code())) {
        return new Session(null, null, null);
      }
      throw classified;
    } catch (SupabaseUnavailableException e) {
      // Same distinction call() makes: the provider failed, not the request - must not be
      // folded into the enumeration defense above, which exists only for genuine 4xx rejections.
      throw serviceUnavailable();
    }
    // GoTrue returns a session when the project auto-confirms, and a bare user (no session) when
    // email confirmation is required. effectiveUser() unifies both; the null-token case below is
    // what AuthResource turns into a "confirm your email" (202) response.
    SupabaseSessionResponse.UserPayload supabaseUser = response.effectiveUser();
    if (supabaseUser == null || supabaseUser.id() == null) {
      throw new AuthException(400, "registration_failed", "Registration did not return a user.");
    }
    UserStore.Upsert upsert = userStore.upsertOnLogin(supabaseUser, preferredLanguage);
    User user = upsert.user();
    if (upsert.created()) {
      registrations.fireAsync(new UserRegistered(user.id, user.email, user.language));
    }
    return new Session(response.accessToken(), response.refreshToken(), user);
  }

  /**
   * Triggers the Supabase recovery email. Best-effort; never leaks whether the email exists.
   *
   * <p>{@code requestedRedirectUri} is validated exactly as on registration, and for a sharper
   * reason: a recovery link can set a password, so a return address chosen by a stranger would be
   * an account takeover rather than merely a leak.
   */
  public void restorePassword(String email, String requestedRedirectUri) {
    String redirectUri = redirectTargets.resolve(requestedRedirectUri);
    call(
        () -> {
          authClient.recover(new PasswordRecoverRequest(email), redirectUri);
          return null;
        });
  }

  /**
   * Turns the session tokens from a legacy Supabase email link into a jZen session. New links use
   * {@link #confirmEmailLink(String, String)} and a one-time token hash. Supabase puts the legacy
   * tokens in the URL <em>fragment</em>, which never reaches a server, so they can only arrive here
   * by the client reading them and posting them back.
   *
   * <p>The access token is therefore an <b>untrusted input</b>, and is validated by presenting it
   * to Supabase ({@code GET /user}) before a single cookie is issued. Supabase is the only party
   * that can say the token is genuine, unexpired, and not revoked; verifying the signature locally
   * would accept one it had already invalidated. The upsert then reconciles the local profile, so
   * a user confirming their email gets the same row login would have created.
   *
   * <p>No language is passed to the upsert, for the reason {@link #toSession} gives: this is not
   * the moment a user chooses a language, and it must not overwrite the one registration recorded.
   */
  public Session exchangeLinkTokens(String accessToken, String refreshToken) {
    if (accessToken == null || accessToken.isBlank()) {
      throw AuthException.unauthorized("This link is missing its sign-in token.");
    }
    SupabaseSessionResponse.UserPayload supabaseUser =
        call(() -> authClient.getUser(bearer(accessToken)));
    if (supabaseUser == null || supabaseUser.id() == null) {
      throw AuthException.unauthorized("This link has expired. Please request a new one.");
    }
    return new Session(accessToken, refreshToken, userStore.upsertOnLogin(supabaseUser, null).user());
  }

  /**
   * Verifies the one-time token hash from a confirmation or recovery email and returns its session.
   *
   * <p>The landing page only displays a Continue action. This is the first operation that sends
   * the hash to GoTrue, so a mail scanner that fetches the GET page cannot spend it. Verification
   * is deliberately a single attempt: GoTrue consumes the hash on success, and retrying after an
   * ambiguous timeout would turn a successful exchange into a false expired-link response.
   */
  public Session confirmEmailLink(String tokenHash, String type) {
    if (!"signup".equals(type) && !"recovery".equals(type)) {
      throw new AuthException(400, "invalid_auth_type", "This email link type is not supported.");
    }
    if (tokenHash == null || tokenHash.isBlank()) {
      throw new AuthException(400, "invalid_auth_link", "This email link is incomplete.");
    }

    SupabaseSessionResponse response;
    try {
      response = authClient.verify(new SupabaseVerifyRequest(tokenHash, type));
    } catch (WebApplicationException e) {
      int status = e.getResponse() == null ? -1 : e.getResponse().getStatus();
      if (status == 429) {
        throw new AuthException(429, "rate_limited", "Too many attempts. Please wait a moment and try again.");
      }
      if (isRejectedEmailToken(e)) {
        throw invalidOrExpiredEmailLink();
      }
      throw serviceUnavailable();
    } catch (RuntimeException e) {
      // Includes the fault-tolerance circuit-open and timeout/transport failures. None says the
      // token was refused; the verification may have succeeded, so never label it expired.
      throw serviceUnavailable();
    }

    if (response == null
        || response.accessToken() == null
        || response.accessToken().isBlank()
        || response.user() == null
        || response.user().id() == null) {
      throw serviceUnavailable();
    }
    Session session = toSession(response);
    // The caller names the type, but the provider has just accepted the hash as that type: a signup
    // hash presented as a recovery one is rejected above. This is the only moment it is known.
    if ("recovery".equals(type)) {
      recoveryGrants.issue(session.accessToken());
    }
    return session;
  }

  private static AuthException invalidOrExpiredEmailLink() {
    return new AuthException(401, "invalid_or_expired", "This email link is invalid or has expired.");
  }

  /** GoTrue's one-time-token rejection is identified by its machine code, never by HTTP alone. */
  private static boolean isRejectedEmailToken(WebApplicationException e) {
    String errorCode = structuredErrorCode(readBody(e));
    return "otp_expired".equals(errorCode) || "invalid_token".equals(errorCode);
  }

  /**
   * Sets a new password for the identity owning {@code accessToken}.
   *
   * <p>Two distinct callers reach this, and DECISIONS ADR-050 is the record of why they are
   * treated differently:
   *
   * <ul>
   *   <li><b>An ordinary signed-in user changing their password</b> must prove they know the
   *       current one — {@code currentPassword} is verified with Supabase's own password grant
   *       before anything is changed. Skipping this would let a hijacked-but-still-valid access
   *       token (an unattended device, an XSS that read it before {@code HttpOnly} existed on some
   *       other client) rotate the password and lock the real owner out permanently.
   *   <li><b>The last step of password recovery</b> cannot supply {@code currentPassword} — not
   *       knowing it is the entire reason recovery exists — so a session holding a {@link
   *       RecoveryGrants} record, written when its recovery link was verified, skips the check. The
   *       record is good for one change (DECISIONS ADR-098).
   * </ul>
   *
   * <p>Both paths finish the same way: the change is followed by a {@code global} revocation of
   * every session the identity holds, then a fresh sign-in with the new password so the device
   * that just changed it is not signed out by its own action. Revoking only the presented session
   * (as an ordinary sign-out does) would leave every other session — including one on a device
   * that no longer should have access — running on the strength of a password that is no longer
   * the account's own. The revoke is deliberately best-effort (see {@link #logout}); the password
   * is already changed by the time it runs, and failing the whole request over a revoke Supabase
   * refused would report success as failure while leaving the change in place regardless.
   *
   * <p>Password rules are Supabase's: a rejected password comes back through {@link
   * #classifySupabaseError} as {@code weak_password}, and jZen does not restate the rule in a
   * second place where the two could drift apart.
   *
   * @return a fresh {@link Session} for the caller's own device, with new tokens the resource
   *     turns into new cookies
   */
  public Session setPassword(String accessToken, String currentPassword, String newPassword) {
    if (newPassword == null || newPassword.isBlank()) {
      throw new AuthException(400, "weak_password", "Please choose a stronger password.");
    }
    SupabaseSessionResponse.UserPayload supabaseUser = call(() -> authClient.getUser(bearer(accessToken)));
    if (supabaseUser == null || supabaseUser.email() == null) {
      throw AuthException.unauthorized("No active session.");
    }
    // Claimed only after getUser has accepted the token, which is what makes its claims trustworthy.
    Optional<OffsetDateTime> recovery = recoveryGrants.claim(accessToken);
    if (recovery.isEmpty()) {
      if (currentPassword == null || currentPassword.isBlank()) {
        throw new AuthException(
            400, "current_password_required", "Please confirm your current password.");
      }
      // A rejection here is classified exactly like a login rejection (invalid_credentials -> the
      // current password is wrong); a provider outage is classified exactly like every other call.
      call(
          () ->
              authClient.token(
                  "password",
                  new SupabaseTokenRequest(supabaseUser.email(), currentPassword, null, null, null)));
    }
    try {
      call(
          () -> {
            authClient.updateUser(bearer(accessToken), new UserUpdateRequest(newPassword));
            return null;
          });
    } catch (RuntimeException e) {
      // A refused new password must leave the person able to choose another.
      recovery.ifPresent(expiresAt -> recoveryGrants.restore(accessToken, expiresAt));
      throw e;
    }
    revoke(accessToken, supabaseUser.id(), LOGOUT_SCOPE_GLOBAL);
    SupabaseSessionResponse fresh =
        call(
            () ->
                authClient.token(
                    "password",
                    new SupabaseTokenRequest(supabaseUser.email(), newPassword, null, null, null)));
    return toSession(fresh);
  }

  private static String bearer(String accessToken) {
    return "Bearer " + accessToken;
  }

  /**
   * Revokes the session upstream, so signing out actually ends it instead of only clearing
   * cookies.
   *
   * <p>Returns whether the revocation landed. <strong>A caller must clear its cookies either
   * way.</strong> The user pressed sign out; if Supabase is unreachable, the honest outcome is
   * "signed out here, still live upstream" — not "we could not sign you out". Failing the request
   * would leave the session cookie in place as well, which is strictly worse on every axis.
   *
   * <p>So the failure is neither fatal nor hidden: it is logged at WARN as the security-relevant
   * event it is, because for the rest of the refresh token's seven days that session can still be
   * resumed by anyone holding it. The log line names the user id and nothing else — no token, no
   * email — the identifier Wave 0 settled on for exactly this purpose.
   *
   * @param accessToken the raw access-token cookie; blank when the caller had no session, in which
   *     case there is nothing upstream to revoke and no call is made
   * @param userId the session's subject, for the log line only; null when it could not be resolved
   */
  public boolean logout(String accessToken, UUID userId) {
    return revoke(accessToken, userId == null ? null : userId.toString(), LOGOUT_SCOPE_LOCAL);
  }

  /**
   * Shared implementation behind {@link #logout} ({@code local}) and {@link #setPassword}
   * ({@code global}). {@code userId} is a raw string rather than a {@link UUID} purely because
   * {@link #setPassword}'s caller is a Supabase {@link SupabaseSessionResponse.UserPayload#id()},
   * and reparsing it to log a value that is never compared against anything would add a failure
   * mode this method does not need.
   */
  private boolean revoke(String accessToken, String userId, String scope) {
    if (accessToken == null || accessToken.isBlank()) {
      // Logging out without a session is not a failure and not an event: a client that has already
      // lost its cookie still calls this, and a stranger can call it at any time.
      return false;
    }
    try {
      authClient.logout(bearer(accessToken), scope);
      return true;
    } catch (WebApplicationException e) {
      /*
       * The provider refuses a token it will not accept with 401 or 403 - which spelling depends on
       * how it failed, and neither is a problem here: both mean the session is already gone, which
       * is the outcome logout wanted. Treating 403 as a failure logged a security warning on the
       * most ordinary path there is (it was observed doing exactly that against a live server).
       * Reachable as a race even now that an unauthenticated caller skips this call entirely: the
       * token can expire between the request being authenticated and this call going out.
       */
      int status = e.getResponse() == null ? -1 : e.getResponse().getStatus();
      if (status == 401 || status == 403) {
        return true;
      }
      LOG.warnf(
          e,
          "Upstream %s logout was refused for user %s (HTTP %d): the affected refresh token(s)"
              + " stay valid until they expire",
          scope,
          userId,
          status);
      return false;
    } catch (RuntimeException e) {
      // Timeout, open circuit breaker, DNS, TLS - Supabase is unreachable rather than refusing.
      LOG.warnf(
          e,
          "Upstream %s logout failed for user %s: the affected session(s) are still live upstream"
              + " and can be resumed with their refresh token(s)",
          scope,
          userId);
      return false;
    }
  }

  /** Silent refresh using the refresh-token cookie. Throws {@link AuthException} (401) if rejected. */
  public Session refresh(String refreshToken) {
    if (refreshToken == null || refreshToken.isBlank()) {
      throw AuthException.unauthorized("Missing refresh token.");
    }
    SupabaseSessionResponse response =
        call(() -> authClient.token("refresh_token", new SupabaseTokenRequest(null, null, refreshToken, null, null)));
    return toSession(response);
  }

  /**
   * The local profile for an already-authenticated user id, or {@code null} if none.
   *
   * <p>Authenticating the caller already read this row: {@link RoleAugmentor} loads it to resolve
   * the role, and attaches it to the identity. Reading it again here was a second round trip to the
   * database — identical SQL, same parameter, a second transaction and so a second persistence
   * context — for ~135 ms of nothing on every authenticated request. So the attached row is used
   * when it is the row being asked for.
   *
   * <p>The identity match is on the id, not merely on the attribute's presence: the framework
   * exposes this method by user id, and an id that is not the authenticated caller's must never be
   * answered with the caller's own row. The fallback is the plain load, which also covers every
   * path where no augmentation happened — a service identity, a caller whose profile did not exist
   * when the request began, or a failed load that was logged and skipped.
   */
  public User currentUser(UUID id) {
    if (id != null && securityIdentity.getAttribute(RoleAugmentor.LOADED_USER) instanceof User user
        && id.equals(user.id)) {
      return user;
    }
    return userStore.findById(id);
  }

  private Session toSession(SupabaseSessionResponse response) {
    if (response.accessToken() == null || response.error() != null || response.user() == null) {
      String detail = response.errorDescription() != null ? response.errorDescription() : "Invalid credentials.";
      throw AuthException.unauthorized(detail);
    }
    /*
     * No language preference is passed: login and refresh must never overwrite a profile's own
     * setting. The argument only seeds a row this call creates, which on these paths means an
     * identity that exists in Supabase but had no local profile yet - it gets the fallback locale
     * and can change it later.
     */
    User user = userStore.upsertOnLogin(response.user(), null).user();
    return new Session(response.accessToken(), response.refreshToken(), user);
  }

  /**
   * Runs a Supabase call and, on a 4xx, translates it into a domain {@link AuthException} with a
   * stable code and a <em>user-safe</em> message. Two things this must never do: name the provider
   * ("Supabase rejected the request." is an internal detail and a small information leak), and hand
   * a raw upstream message to the client. The client keys on the {@code code} to show localized
   * wording; the message here is only a safe fallback.
   */
  private <T> T call(java.util.function.Supplier<T> supabaseCall) {
    try {
      return supabaseCall.get();
    } catch (WebApplicationException e) {
      throw classifySupabaseError(e);
    } catch (SupabaseUnavailableException e) {
      // The provider itself failed (5xx), not the request - distinct from every 4xx branch
      // below, which all mean "Supabase understood and rejected this." Surfacing it as 401 would
      // read to the caller as a wrong password instead of an outage.
      throw serviceUnavailable();
    }
  }

  private static AuthException serviceUnavailable() {
    return new AuthException(503, "service_unavailable", "The identity service is temporarily unavailable.");
  }

  private static final ObjectMapper JSON = new ObjectMapper();

  /**
   * GoTrue's own {@code error_code} to jZen's stable {@code AuthException} code + status, keyed
   * on the structured field GoTrue has shipped since 2024 rather than on a substring of its human
   * message. A wording change upstream ("Password should be at least 6 characters." becoming
   * anything else) used to silently degrade every branch below at once, because the substring
   * fallback was the *only* signal; it is now the fallback for a GoTrue version old enough not to
   * send {@code error_code} at all.
   */
  private static final Map<String, AuthException> BY_ERROR_CODE =
      Map.ofEntries(
          Map.entry(
              "email_not_confirmed",
              new AuthException(401, "email_not_confirmed", "Your email is not confirmed yet.")),
          Map.entry(
              "user_already_exists",
              // register() intercepts this code and turns it into the neutral 202 outcome, so it
              // never reaches the client; login/refresh cannot produce it.
              new AuthException(409, "email_taken", "An account with this email already exists.")),
          Map.entry(
              "email_exists",
              new AuthException(409, "email_taken", "An account with this email already exists.")),
          Map.entry(
              "weak_password",
              new AuthException(400, "weak_password", "Please choose a stronger password.")),
          Map.entry(
              "email_address_invalid",
              new AuthException(400, "invalid_email", "That email address looks invalid.")),
          Map.entry(
              "over_email_send_rate_limit",
              new AuthException(
                  429, "rate_limited", "Too many attempts. Please wait a moment and try again.")),
          Map.entry(
              "invalid_credentials",
              new AuthException(401, "invalid_credentials", "Incorrect email or password.")));

  private AuthException classifySupabaseError(WebApplicationException e) {
    String body = readBody(e);
    String errorCode = structuredErrorCode(body);
    AuthException byCode = errorCode == null ? null : BY_ERROR_CODE.get(errorCode);
    return byCode != null ? byCode : classifyBySubstring(body);
  }

  private static String readBody(WebApplicationException e) {
    try {
      jakarta.ws.rs.core.Response resp = e.getResponse();
      if (resp != null && resp.hasEntity()) {
        return resp.readEntity(String.class);
      }
    } catch (RuntimeException ignore) {
      // No readable body; fall through to the generic case.
    }
    return "";
  }

  /** {@code null} for a body that is not JSON, or JSON without an {@code error_code} field. */
  private static String structuredErrorCode(String body) {
    if (body == null || body.isBlank()) {
      return null;
    }
    try {
      JsonNode node = JSON.readTree(body);
      JsonNode code = node.get("error_code");
      return code != null && code.isTextual() ? code.asText() : null;
    } catch (java.io.IOException e) {
      return null;
    }
  }

  /**
   * The pre-structured-field fallback: keys on a substring of GoTrue's human-readable message.
   * Kept for a GoTrue version old enough to omit {@code error_code}; every branch here is
   * documented as a fallback, not the primary classification.
   */
  private static AuthException classifyBySubstring(String body) {
    String b = body == null ? "" : body.toLowerCase(java.util.Locale.ROOT);
    if (contains(b, "email_not_confirmed", "email not confirmed", "not confirmed")) {
      return new AuthException(401, "email_not_confirmed", "Your email is not confirmed yet.");
    }
    if (contains(b, "already registered", "user_already_exists", "email_exists")) {
      return new AuthException(409, "email_taken", "An account with this email already exists.");
    }
    if (contains(b, "weak_password", "password should", "password is too")) {
      return new AuthException(400, "weak_password", "Please choose a stronger password.");
    }
    if (contains(b, "email_address_invalid", "unable to validate email", "invalid format")) {
      return new AuthException(400, "invalid_email", "That email address looks invalid.");
    }
    if (contains(b, "over_email_send_rate_limit", "rate limit", "too many requests")) {
      return new AuthException(
          429, "rate_limited", "Too many attempts. Please wait a moment and try again.");
    }
    if (contains(b, "invalid_credentials", "invalid_grant", "invalid login")) {
      return new AuthException(401, "invalid_credentials", "Incorrect email or password.");
    }
    // Unknown 4xx: a safe, generic message. Never the upstream text.
    return new AuthException(401, "unauthorized", "We could not complete your request.");
  }

  private static boolean contains(String haystack, String... needles) {
    for (String n : needles) {
      if (haystack.contains(n)) {
        return true;
      }
    }
    return false;
  }
}
