// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The moderation queue, one page at a time.
///
/// `GET /reports` is bounded now: it used to answer with every open report in
/// the deployment and re-check visibility channel by channel, at several
/// indexed queries each, so one request's cost was set by how many reports
/// members had filed. The queue is a work list that can outgrow a screen either
/// way, so the client pages rather than the server answering with all of it.
///
/// Channels the caller cannot moderate are excluded server-side *before* the
/// limit, which is what lets "more to load" simply be "the page came back
/// full". An earlier pass filtered after the limit, and then a short page meant
/// either "some of that window was restricted" or "the queue ended" with
/// nothing in the response telling them apart - so a moderator denied
/// MANAGE_MESSAGES in one busy channel stopped paging early, and a wholly
/// restricted first window read as an empty queue.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/paged_list_controller.dart';
import '../../../providers/providers.dart';

/// How many reports to ask for at a time. Under the server's own 200 ceiling,
/// and enough that a small deployment never sees a second page.
const int reportsPageSize = 50;

typedef ReportsState = PagedState<api.Report, Null>;

class ReportsController extends AutoDisposeNotifier<ReportsState>
    with PagedList<api.Report, Null> {
  @override
  ReportsState build() {
    refreshOn<api.ReportsChanged>();
    return startPaging(null);
  }

  @override
  Future<PagedPage<api.Report>> fetch(
    api.Report? after, {
    required bool Function() superseded,
  }) async {
    final page = await ref
        .read(apiProvider)
        .listOpenReports(
          after: after?.createdAt,
          afterId: after?.id,
          limit: reportsPageSize,
        );
    return (items: page, more: page.length >= reportsPageSize);
  }

  @override
  String loadAction({required bool first}) =>
      first ? 'load the reports' : 'load more reports';
}

final reportsControllerProvider =
    NotifierProvider.autoDispose<ReportsController, ReportsState>(
      ReportsController.new,
    );
