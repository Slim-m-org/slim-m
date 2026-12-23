// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'canvas_engine.dart';

const _readFailureTag = 'load canvas contents';

/// The region reads of [CanvasEngine]: one pass over the padded view, and the
/// background walk over the rest of the board once it lands.
extension CanvasEngineReads on CanvasEngine {
  /// Whether every object of the board has been read, so one that is missing here is gone.
  bool get boardRead => _boardPaged && !_paging;

  CanvasCommitQueue _newCommitQueue() => CanvasCommitQueue(
    onWrite: _opening.viewerActed,
    client: _client,
    channelId: channelId,
    onPlaced: _apply,
    onFailed: (id, message) {
      document
        ..kill(id)
        ..refresh();
      reportError(message);
    },
    onRemoved: (id) {
      document
        ..removeObject(id)
        // The removal's seq is unread; the cursor bounds it, and the feed replays it if a stale read lands first.
        ..confirmRemoved([id], sync.asOfSeq ?? 0)
        ..refresh();
      reportError('That stroke was erased while it was being saved.');
    },
    onEraseOnConfirm: (id) => unawaited(ops.eraseOnConfirm(id)),
    timedOutUntil: () => _ref.read(meProvider).valueOrNull?.timedOutUntil,
    onUnsaved: (id, {required unsaved}) =>
        document.setUnsaved(id, unsaved: unsaved),
  );

  CanvasOpsController _newOpsController() => CanvasOpsController(
    channelId: channelId,
    client: _client,
    document: document,
    commits: commits,
    onError: _reportRefusedWrite,
    onRemoveFailed: () {
      _fetched = null;
      return fetch(keepError: true);
    },
    isLocked: objectLocks.isLocked,
    typed: _ref.read(canvasTextOutboxProvider),
    deleted: _ref.read(canvasDeletedIdsProvider),
    onWrite: _opening.viewerActed,
    onObjectPlaced: hydrator.hydrate,
    onUnknownOutcome: sync.caughtUp,
  );

  /// Ends in the same turn it decides to, so a read asked for in between
  /// starts a pass of its own instead of joining one that is over.
  Future<void> _readUntilSettled(bool keepError) async {
    var keep = keepError;
    var staleReads = 0;
    while (mounted) {
      _readAgain = false;
      _readAgainKeepsError = true;
      final stale = await _readRegionOnce(keepError: keep);
      staleReads = stale ? staleReads + 1 : 0;
      if (staleReads >= maxStaleTileReads) {
        // Every answer arrived older than the document; try again after a pause rather than spin.
        _loadRetry.schedule(() {
          if (mounted) unawaited(fetch());
        });
        break;
      }
      if (!stale && !_readAgain) break;
      keep = _readAgainKeepsError && keepError;
    }
    _reading = null;
  }

  api.CanvasRect _wireRect(Rect region) => api.CanvasRect(
    minX: region.left,
    minY: region.top,
    maxX: region.right,
    maxY: region.bottom,
  );

  Future<api.CanvasViewport> _readRect(Rect region) =>
      _client.canvasViewport(channelId, region: _wireRect(region), limit: 2000);

  /// Returns whether the page was older than the document and must be read again.
  Future<bool> _readRegionOnce({required bool keepError}) async {
    final region = _padded(document.worldView);
    if (region.width <= 0 || region.height <= 0) return false;
    try {
      final page = await _readRect(region);
      if (!mounted) return false;
      _loadRetry.succeeded();
      if (_applyPage(page, region, keepError: keepError)) return true;
    } on api.ForbiddenException catch (error, stack) {
      _readFailed(error, stack, canvasUnavailableMessage);
    } on api.NotFoundException catch (error, stack) {
      // A deleted channel never comes back, so retrying only hammers the server.
      _readFailed(error, stack, canvasUnavailableMessage);
    } on api.ApiException catch (error, stack) {
      _readFailed(error, stack, CanvasEngine.genericLoadError);
      if (mounted) {
        _loadRetry.schedule(() {
          if (mounted) unawaited(fetch());
        });
      }
    }
    return false;
  }

  /// Returns whether the page was stale; otherwise the page is applied.
  bool _applyPage(
    api.CanvasViewport page,
    Rect region, {
    required bool keepError,
  }) {
    final outcome = sync.applyViewport(
      page,
      region,
      onObject: hydrator.hydrate,
    );
    if (outcome == CanvasPageOutcome.stale) return true;
    // Before refresh(), which reaches _onCameraMoved at once; clears only the read's own failures, never an action's message.
    _emit(
      (s) => s.copyWith(
        loading: false,
        clearError: !keepError && _isReadFailure(s.error),
      ),
    );
    // A truncated page is not coverage: recording it would let the next pan skip what this read never returned.
    _fetched = page.hasMore ? null : region;
    document.refresh();
    hydrator.hydrateVisible();
    if (!_boardPaged) unawaited(_pageBoard(page));
    return false;
  }

  void _readFailed(api.ApiException error, StackTrace stack, String message) {
    api.reportFailure(api.LogTag.ui, _readFailureTag, error, stack);
    if (mounted) _emit((s) => s.copyWith(loading: false, error: message));
  }

  bool _isReadFailure(String? error) =>
      error == CanvasEngine.genericLoadError ||
      error == canvasUnavailableMessage;

  /// The visible area is up; this brings in the rest, quietly, and says how far it is.
  Future<void> _pageBoard(api.CanvasViewport first) async {
    if (_paging) return;
    _paging = true;
    _boardPaged = true;
    const world = Rect.fromLTRB(
      -worldLimit,
      -worldLimit,
      worldLimit,
      worldLimit,
    );
    void progress(int? total) {
      if (mounted) {
        _emit(
          (s) => s.copyWith(
            paging: CanvasPaging(
              loaded: document.objectCount.value,
              total: total ?? first.totalObjects,
            ),
          ),
        );
      }
    }

    try {
      progress(first.totalObjects);
      final complete = await CanvasBoardPager(
        read: (cursor) => _client.canvasViewportPage(
          channelId,
          region: _wireRect(world),
          cursorSeq: cursor,
          limit: 2000,
        ),
        apply: (page) {
          final outcome = sync.applyViewport(
            page,
            world,
            onObject: hydrator.hydrate,
            listsWholeRegion: false,
          );
          document.refresh();
          return outcome;
        },
        onProgress: progress,
        isCancelled: () => !mounted,
      ).run();
      if (!mounted) return;
      if (complete) _fetched = world;
      _opening.settle();
      _emit((s) => s.copyWith(truncated: !complete, clearPaging: true));
    } on api.ApiException catch (error, stack) {
      api.reportFailure(
        api.LogTag.ui,
        'load the rest of the canvas',
        error,
        stack,
      );
      _boardPaged = false;
      if (mounted) {
        _opening.settle();
        _emit((s) => s.copyWith(clearPaging: true));
      }
    } finally {
      _paging = false;
    }
  }

  /// A pan re-reads once the camera has settled, never per frame.
  /// A content-only notification reports the same world view as last time, so it returns early; otherwise a truncated region reschedules a fetch forever.

  void _onCameraMoved() {
    final view = document.worldView;
    if (view == _lastCameraView) return;
    final isFirstView = _lastCameraView == null;
    _lastCameraView = view;
    final fetched = _fetched;
    if (fetched != null &&
        fetched.contains(view.topLeft) &&
        fetched.contains(view.bottomRight)) {
      // Inside what is already fetched, only a bitmap evicted off screen can be missing.
      _panDebounce?.cancel();
      _panDebounce = Timer(
        const Duration(milliseconds: 150),
        hydrator.hydrateVisible,
      );
      return;
    }
    _panDebounce?.cancel();
    if (isFirstView) {
      unawaited(fetch());
      return;
    }
    _panDebounce = Timer(
      const Duration(milliseconds: 150),
      () => unawaited(fetch()),
    );
  }

  Rect _padded(Rect view) {
    final wide = view.inflate(view.width.clamp(1, 4000) / 2);
    return Rect.fromLTRB(
      wide.left.clamp(-worldLimit, worldLimit),
      wide.top.clamp(-worldLimit, worldLimit),
      wide.right.clamp(-worldLimit, worldLimit),
      wide.bottom.clamp(-worldLimit, worldLimit),
    );
  }
}
