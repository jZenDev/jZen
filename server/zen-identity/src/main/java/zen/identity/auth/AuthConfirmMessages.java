package zen.identity.auth;

import io.quarkus.qute.i18n.Message;
import io.quarkus.qute.i18n.MessageBundle;

/**
 * The wording of the {@code /auth/confirm} landing page. English here, Ukrainian in
 * {@link AuthConfirmMessagesUk}.
 *
 * <p>An application adds a language jZen does not ship with a file of these keys at
 * {@code src/main/resources/messages/zenAuthConfirm_<tag>.properties}, and lists the tag in
 * {@code zen.i18n.supported}. No Java is needed.
 */
@MessageBundle(value = "zenAuthConfirm", locale = "en")
public interface AuthConfirmMessages {

  /** The page title and heading. */
  @Message("Continue")
  String heading();

  /** The sentence above the link. */
  @Message("Continue to finish signing in.")
  String prompt();

  /** The text of the link itself. */
  @Message("Continue")
  String action();

  /** Shown instead of the link when the address carries no usable token. */
  @Message("This email link is incomplete.")
  String incompleteLink();

  /** Shown instead of the link when the link type is neither signup nor recovery. */
  @Message("This email link type is not supported.")
  String unsupportedType();

  /** Shown instead of the link when the return address is not on the allowlist. */
  @Message("This return address is not available.")
  String unavailableTarget();
}
