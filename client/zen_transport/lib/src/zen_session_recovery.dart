/// Renews the session behind a `ZenClient`'s cookies, and says whose session it is.
///
/// The two belong together. The cookies belong to the device, not to the request that carried
/// them, so "some session was renewed" does not say that a refused request may be sent again:
/// another person may have signed in while it was waiting, and their cookies would carry it into
/// their data. `ZenClient` therefore compares [currentSession] as it was when the request left
/// with what it is once the renewal is done, and sends the request again only when nothing changed.
///
/// Implemented by whatever signs people in, because nothing else sees every change of session.
/// `SupabaseIdentityRepository` in `zen_identity` is the framework's implementation.
abstract interface class ZenSessionRecovery {
  /// A value standing for the signed-in session, compared with `==`; null when it is not known
  /// whose the cookies are.
  ///
  /// It must keep its value while one person's session is renewed, and must change, never to
  /// return, once that session has ended or someone else has signed in. It must be null while
  /// nobody is signed in, and while a sign-in or sign-out is under way: the cookies change before
  /// the caller learns the outcome, so in between they may already be the next person's.
  ///
  /// A user id is not enough on its own, because it repeats when the same person signs in again
  /// after somebody else.
  Object? get currentSession;

  /// Tries to renew the session; returns whether [currentSession]'s own session is usable again.
  ///
  /// False when the renewal was refused, and false when it succeeded for another person.
  Future<bool> renewSession();
}
