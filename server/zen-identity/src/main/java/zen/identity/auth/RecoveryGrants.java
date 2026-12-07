package zen.identity.auth;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;
import jakarta.transaction.Transactional;
import java.io.IOException;
import java.time.Clock;
import java.time.Duration;
import java.time.OffsetDateTime;
import java.util.Base64;
import java.util.Optional;
import java.util.UUID;
import org.jboss.logging.Logger;

/**
 * The server's own record that a session came from a password-recovery link (DECISIONS ADR-098).
 *
 * <p>It has to be recorded because the identity provider does not say: GoTrue marks the session
 * from any emailed one-time hash {@code otp}, whether it confirmed a signup or recovered a
 * password. It is held in the database, not in the token or a cookie, so nothing the caller sends
 * can create it, and it survives the process being replaced between the link and the new password.
 *
 * <p>The record is keyed by the access token's {@code session_id} claim, which a renewed token of
 * the same session keeps. The claim is read here without verifying the signature, so a caller of
 * this class must hold a token the provider vouches for: one it has just returned, or one it has
 * just accepted.
 */
@ApplicationScoped
public class RecoveryGrants {

  /** How long after the link is verified the new password may be set without the old one. */
  static final Duration TTL = Duration.ofMinutes(15);

  private static final Logger LOG = Logger.getLogger(RecoveryGrants.class);
  private static final String SESSION_ID_CLAIM = "session_id";
  private static final ObjectMapper JSON = new ObjectMapper();

  private final Clock clock;

  @Inject
  public RecoveryGrants(Clock clock) {
    this.clock = clock;
  }

  /** Records that the session behind {@code accessToken} was opened by a recovery link. */
  @Transactional
  public void issue(String accessToken) {
    OffsetDateTime now = OffsetDateTime.now(clock);
    RecoveryGrant.delete("expiresAt <= ?1", now);

    Optional<UUID> sessionId = sessionId(accessToken);
    if (sessionId.isEmpty()) {
      // The link is already spent, so the person keeps the session; but they will be asked for a
      // password they do not know, and only this line says why.
      LOG.warnf(
          "A recovery session's access token has no %s claim: its password cannot be reset",
          SESSION_ID_CLAIM);
      return;
    }
    RecoveryGrant grant = new RecoveryGrant();
    grant.sessionId = sessionId.get();
    grant.expiresAt = now.plus(TTL);
    grant.persist();
  }

  /**
   * Takes the session's unexpired grant, if it has one, and returns when it would have expired. A
   * recovery link is good for one password change, so the grant is gone before the change is made:
   * of two requests arriving together only one gets it, and nothing is left to write once the
   * password has changed.
   */
  @Transactional
  public Optional<OffsetDateTime> claim(String accessToken) {
    Optional<UUID> sessionId = sessionId(accessToken);
    if (sessionId.isEmpty()) {
      return Optional.empty();
    }
    RecoveryGrant grant = RecoveryGrant.findById(sessionId.get());
    if (grant == null) {
      return Optional.empty();
    }
    OffsetDateTime expiresAt = grant.expiresAt;
    long taken =
        RecoveryGrant.delete(
            "sessionId = ?1 and expiresAt > ?2", sessionId.get(), OffsetDateTime.now(clock));
    return taken == 1 ? Optional.of(expiresAt) : Optional.empty();
  }

  /** Gives back a claimed grant, with the expiry it had, when no password was changed after all. */
  @Transactional
  public void restore(String accessToken, OffsetDateTime expiresAt) {
    sessionId(accessToken)
        .ifPresent(
            id -> {
              RecoveryGrant grant = new RecoveryGrant();
              grant.sessionId = id;
              grant.expiresAt = expiresAt;
              RecoveryGrant.getEntityManager().merge(grant);
            });
  }

  /** The {@code session_id} claim of a JWT, or empty for anything that does not carry one. */
  private static Optional<UUID> sessionId(String accessToken) {
    if (accessToken == null) {
      return Optional.empty();
    }
    String[] parts = accessToken.split("\\.");
    if (parts.length != 3) {
      return Optional.empty();
    }
    try {
      JsonNode claim = JSON.readTree(Base64.getUrlDecoder().decode(parts[1])).path(SESSION_ID_CLAIM);
      return claim.isTextual() ? Optional.of(UUID.fromString(claim.asText())) : Optional.empty();
    } catch (IOException | IllegalArgumentException e) {
      return Optional.empty();
    }
  }
}
