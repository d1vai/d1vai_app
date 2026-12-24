/// Drops results that arrive too late.
///
/// After a project switch every earlier request is void. Within one project a
/// newer send takes away an older response's right to change the current
/// session.
class RequestGuard {
  int _generation = 0;
  int _version = 0;

  void switchProject() => _generation += 1;

  /// Starts a send.
  RequestTicket begin() {
    _version += 1;
    return observe();
  }

  /// For reads such as history loading: [RequestTicket.latest] turns false
  /// once a send starts afterwards.
  RequestTicket observe() => RequestTicket._(this, _generation, _version);
}

class RequestTicket {
  const RequestTicket._(this._guard, this._generation, this._version);

  final RequestGuard _guard;
  final int _generation;
  final int _version;

  bool get sameProject => _guard._generation == _generation;

  bool get latest => sameProject && _guard._version == _version;
}
