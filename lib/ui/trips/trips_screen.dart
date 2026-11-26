import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/units.dart';
import '../../data/app_providers.dart';
import '../../data/offline/offline_providers.dart';
import '../../data/offline/offline_repository.dart';
import '../../data/routes/route_exporter.dart';
import '../../data/routes/route_models.dart';
import '../../data/settings/favorites_repository.dart';
import '../../data/settings/route_plans_repository.dart';
import '../../data/settings/settings_repository.dart';
import '../detail/route_detail_screen.dart';
import '../strings.dart';
import '../widgets/common.dart';

/// 首页“我的行程”：用户导入、手绘、收藏的线路（docs/redesign-v2.md）。
///
/// 导入是第一入口；自制示例线路置底，仅供体验。
class TripsScreen extends ConsumerStatefulWidget {
  const TripsScreen({super.key});

  @override
  ConsumerState<TripsScreen> createState() => _TripsScreenState();
}

class _TripsScreenState extends ConsumerState<TripsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final settings = ref.read(settingsProvider);
      if (!settings.hasCompletedOnboarding || !settings.privacyAccepted) {
        context.push('/onboarding');
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _showAddSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.file_upload_outlined),
              title: const Text(S.importRoute),
              subtitle: const Text(S.importTrackHint),
              onTap: () {
                Navigator.pop(ctx);
                context.push('/import');
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_road),
              title: const Text(S.drawRoute),
              subtitle: const Text(S.drawRouteHint),
              onTap: () {
                Navigator.pop(ctx);
                context.push('/planner');
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(HikingRoute route) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.tripsDeleteTitle(route.name)),
        content: const Text(S.deleteTripDetail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(S.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(S.delete),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(favoritesProvider.notifier).remove(route.id);
      await ref.read(routePlansProvider.notifier).remove(route.id);
    }
  }

  Future<void> _renameRoute(HikingRoute route) async {
    final nextName = await showDialog<String>(
      context: context,
      builder: (_) => _RenameRouteDialog(initialName: route.name),
    );
    if (nextName != null && nextName.isNotEmpty) {
      await ref.read(favoritesProvider.notifier).rename(route.id, nextName);
    }
  }

  void _exportRoute(HikingRoute route) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                S.plannerExportTitle,
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text(S.plannerCopyGpx),
              onTap: () async {
                final gpx = RouteExporter.toGpx(route);
                await Clipboard.setData(ClipboardData(text: gpx));
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text(S.plannerGpxCopied)),
                  );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text(S.plannerCopyKml),
              onTap: () async {
                final kml = RouteExporter.toKml(route);
                await Clipboard.setData(ClipboardData(text: kml));
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text(S.plannerKmlCopied)),
                  );
                }
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _open(HikingRoute route) {
    context.push('/route/${route.id}', extra: RouteDetailArgs(route: route));
  }

  @override
  Widget build(BuildContext context) {
    // 最近加入的在前。
    final trips = ref.watch(favoritesProvider).reversed.toList();
    final samples = ref.watch(sampleRoutesProvider).value ?? const [];
    final imperial = ref.watch(settingsProvider).imperial;
    final offlineEntries = ref.watch(offlineEntriesProvider).value;
    final validOffline = offlineEntries == null
        ? const <OfflineEntry>[]
        : [
            for (final e in offlineEntries)
              if (e.trip != null) e,
          ];
    final nowUtc = ref.read(weatherNowProvider)();
    final staleOffline = validOffline
        .where((e) => e.trip!.needsUpdate(nowUtc))
        .length;
    final offlineSubtitle = validOffline.isEmpty
        ? S.tripsOfflineSubtitle
        : S.tripsOfflineStatus(validOffline.length, staleOffline);
    final q = _query.trim().toLowerCase();
    final filteredTrips = q.isEmpty
        ? trips
        : trips.where((r) => r.name.toLowerCase().contains(q)).toList();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text(S.myTrips),
        actions: [
          IconButton(
            tooltip: S.addTrip,
            icon: const Icon(Icons.add),
            onPressed: _showAddSheet,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.offline_pin_outlined),
              title: const Text(S.tripsOfflineTitle),
              subtitle: Text(offlineSubtitle),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/offline'),
            ),
          ),
          if (trips.length >= 4)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: S.tripsSearchHint,
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: S.tripsClearSearch,
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        ),
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          if (trips.isEmpty)
            _EmptyTrips(
              onImport: () => context.push('/import'),
              onDraw: () => context.push('/planner'),
            )
          else if (filteredTrips.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  S.tripsNoMatches,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            )
          else
            for (final r in filteredTrips)
              _TripCard(
                route: r,
                imperial: imperial,
                onTap: () => _open(r),
                onRename: () => _renameRoute(r),
                onEdit: () => context.push('/planner', extra: r),
                onExport: () => _exportRoute(r),
                onDelete: () => _confirmDelete(r),
              ),
          if (_supportsOpenWith && trips.isNotEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: GranularityNotice(text: S.openWithHint),
            ),
          const SizedBox(height: 16),
          Text(S.exampleRoutes, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final r in samples)
            _TripCard(
              route: r,
              imperial: imperial,
              onTap: () => _open(r),
            ),
        ],
      ),
    );
  }
}

/// “用山晴打开”：Android 与 iOS 均已接入（Web 无此能力）。
bool get _supportsOpenWith =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

class _EmptyTrips extends StatelessWidget {
  const _EmptyTrips({required this.onImport, required this.onDraw});

  final VoidCallback onImport;
  final VoidCallback onDraw;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.route, size: 36, color: theme.colorScheme.primary),
            const SizedBox(height: 8),
            Text(
              S.emptyTripsTitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            const Text(
              S.emptyTripsBody,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onImport,
              icon: const Icon(Icons.file_upload_outlined),
              label: const Text(S.importRoute),
            ),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: onDraw,
              icon: const Icon(Icons.edit_road),
              label: const Text(S.drawRoute),
            ),
            if (_supportsOpenWith) ...[
              const SizedBox(height: 10),
              const Text(
                S.openWithHint,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, height: 1.5),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TripCard extends StatelessWidget {
  const _TripCard({
    required this.route,
    required this.imperial,
    required this.onTap,
    this.onRename,
    this.onEdit,
    this.onExport,
    this.onDelete,
  });

  final HikingRoute route;
  final bool imperial;
  final VoidCallback onTap;
  final VoidCallback? onRename;
  final VoidCallback? onEdit;
  final VoidCallback? onExport;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final ascent = route.totalAscentM;
    final facts = [
      Units.distanceKm(route.totalDistanceM / 1000, imperial: imperial),
      if (ascent != null) '↑${Units.elevationM(ascent, imperial: imperial)}',
      if (route.durationDesc != null) route.durationDesc!,
      routeOriginLabel(route.origin),
    ].join(' · ');
    final hasActions =
        onDelete != null || onRename != null || onEdit != null || onExport != null;
    return Card(
      child: ListTile(
        onTap: onTap,
        leading: const Icon(Icons.hiking),
        title: Row(
          children: [
            Flexible(child: Text(route.name, overflow: TextOverflow.ellipsis)),
            if (route.isDemo) ...[const SizedBox(width: 6), const DemoBadge()],
          ],
        ),
        subtitle: Text(
          facts,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
        trailing: !hasActions
            ? const Icon(Icons.chevron_right)
            : PopupMenuButton<String>(
                tooltip: S.more,
                onSelected: (value) {
                  switch (value) {
                    case 'rename':
                      onRename?.call();
                    case 'edit':
                      onEdit?.call();
                    case 'export':
                      onExport?.call();
                    case 'delete':
                      onDelete?.call();
                  }
                },
                itemBuilder: (_) => [
                  if (onRename != null)
                    const PopupMenuItem(
                      value: 'rename',
                      child: Text(S.tripsRename),
                    ),
                  if (onEdit != null)
                    const PopupMenuItem(
                      value: 'edit',
                      child: Text(S.tripsEditInPlanner),
                    ),
                  if (onExport != null)
                    const PopupMenuItem(
                      value: 'export',
                      child: Text(S.tripsExportTrack),
                    ),
                  if (onDelete != null)
                    const PopupMenuItem(
                      value: 'delete',
                      child: Text(S.delete),
                    ),
                ],
              ),
      ),
    );
  }
}

class _RenameRouteDialog extends StatefulWidget {
  const _RenameRouteDialog({required this.initialName});

  final String initialName;

  @override
  State<_RenameRouteDialog> createState() => _RenameRouteDialogState();
}

class _RenameRouteDialogState extends State<_RenameRouteDialog> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialName,
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text(S.tripsRenameTitle),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: S.tripsRenameLabel,
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text(S.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctrl.text.trim()),
          child: const Text(S.save),
        ),
      ],
    );
  }
}
