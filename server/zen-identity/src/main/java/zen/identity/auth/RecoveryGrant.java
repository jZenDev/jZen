package zen.identity.auth;

import io.quarkus.hibernate.orm.panache.PanacheEntityBase;
import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.Id;
import jakarta.persistence.Table;
import java.time.OffsetDateTime;
import java.util.UUID;

/** One row of {@code zen_recovery_grants}; {@link RecoveryGrants} is the only thing that uses it. */
@Entity
@Table(name = "zen_recovery_grants")
public class RecoveryGrant extends PanacheEntityBase {

  @Id
  @Column(name = "session_id")
  public UUID sessionId;

  @Column(name = "expires_at", nullable = false)
  public OffsetDateTime expiresAt;
}
