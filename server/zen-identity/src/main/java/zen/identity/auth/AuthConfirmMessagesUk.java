package zen.identity.auth;

import io.quarkus.qute.i18n.Localized;
import io.quarkus.qute.i18n.Message;

/** The Ukrainian wording of the {@code /auth/confirm} landing page. */
@Localized("uk")
public interface AuthConfirmMessagesUk extends AuthConfirmMessages {

  @Override
  @Message("Продовжити")
  String heading();

  @Override
  @Message("Продовжіть, щоб завершити вхід.")
  String prompt();

  @Override
  @Message("Продовжити")
  String action();

  @Override
  @Message("Це посилання з листа неповне.")
  String incompleteLink();

  @Override
  @Message("Цей тип посилання з листа не підтримується.")
  String unsupportedType();

  @Override
  @Message("Ця адреса повернення недоступна.")
  String unavailableTarget();
}
