import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

/// A snapshot of the rewards saved on NODE, not a recalculation of activity.
/// The firmware must persist the revision and increment it on every change.
@immutable
class NodeRewardProgress {
  final int revision;
  final int tokens;
  final int currentStreak;
  final int bestStreak;

  const NodeRewardProgress({
    required this.revision,
    required this.tokens,
    required this.currentStreak,
    required this.bestStreak,
  });

  const NodeRewardProgress.empty()
      : revision = 0,
        tokens = 0,
        currentStreak = 0,
        bestStreak = 0;

  static int _nonnegative(dynamic value) {
    if (value is int && value >= 0) return value;
    return 0;
  }

  factory NodeRewardProgress.fromFirestore(Map<String, dynamic>? data) {
    return NodeRewardProgress(
      revision: _nonnegative(data?['revision']),
      tokens: _nonnegative(data?['tokens']),
      currentStreak: _nonnegative(data?['currentStreak']),
      bestStreak: _nonnegative(data?['bestStreak']),
    );
  }

  /// Use the SAME single-line format for the programming file and BLE log:
  /// Reward State: revision=12 tokens=25 streak=3 best=7
  String toWireLine() =>
      'Reward State: revision=$revision tokens=$tokens '
      'streak=$currentStreak best=$bestStreak';

  static final RegExp _wirePattern = RegExp(
    r'^Reward State:\s*revision=(\d+)\s+tokens=(\d+)\s+streak=(\d+)\s+best=(\d+)\s*$',
    caseSensitive: false,
  );

  /// Ignore incomplete BLE chunks. Return the LAST complete snapshot in a log.
  static NodeRewardProgress? fromDeviceLog(String log) {
    final end = log.lastIndexOf('\n');
    if (end < 0) return null;

    final completeLines = log.substring(0, end + 1).split('\n');
    for (final line in completeLines.reversed) {
      final match = _wirePattern.firstMatch(line.trim());
      if (match == null) continue;
      final numbers = [
        for (var i = 1; i <= 4; i++) int.tryParse(match.group(i)!),
      ];
      if (numbers.any((n) => n == null)) continue;
      final revision = numbers[0]!;
      final tokens = numbers[1]!;
      final current = numbers[2]!;
      final best = numbers[3]!;
      if (best < current) continue;
      return NodeRewardProgress(
        revision: revision,
        tokens: tokens,
        currentStreak: current,
        bestStreak: best,
      );
    }
    return null;
  }
}

class NodeRewardProgressStore {
  const NodeRewardProgressStore();

  DocumentReference<Map<String, dynamic>> _document(
    String clinicId,
    String patientId,
  ) {
    if (clinicId.trim().isEmpty || patientId.trim().isEmpty ||
        clinicId.contains('/') || patientId.contains('/')) {
      throw ArgumentError('A valid clinic and patient must be selected.');
    }
    return FirebaseFirestore.instance
        .collection('clinics')
        .doc(clinicId)
        .collection('patients')
        .doc(patientId)
        .collection('rewardState')
        .doc('current');
  }

  Stream<NodeRewardProgress?> watch({
    required String clinicId,
    required String patientId,
  }) {
    return _document(clinicId, patientId).snapshots().map(
          (snapshot) => snapshot.exists
              ? NodeRewardProgress.fromFirestore(snapshot.data())
              : null,
        );
  }

  /// Never use an offline Firestore cache when reprogramming a device.
  Future<NodeRewardProgress> loadForProgramming({
    required String clinicId,
    required String patientId,
  }) async {
    final snapshot = await _document(clinicId, patientId).get(
      const GetOptions(source: Source.server),
    );
    if (!snapshot.exists) return const NodeRewardProgress.empty();
    return NodeRewardProgress.fromFirestore(snapshot.data());
  }

  /// The backend accepts only a strictly newer device revision. A replayed
  /// BLE log must not roll tokens or a streak back to an older value.
  Future<void> syncFromDevice({
    required String clinicId,
    required String patientId,
    required NodeRewardProgress progress,
  }) async {
    final function = FirebaseFunctions.instanceFor(region: 'us-central1')
        .httpsCallable('syncNodeRewardProgress');
    await function.call<Map<String, dynamic>>({
      'clinicId': clinicId,
      'patientId': patientId,
      'revision': progress.revision,
      'tokens': progress.tokens,
      'currentStreak': progress.currentStreak,
      'bestStreak': progress.bestStreak,
    });
  }
}

/// Shared live widget for both patient and provider dashboards.
class NodeRewardProgressPanel extends StatefulWidget {
  final String clinicId;
  final String patientId;

  const NodeRewardProgressPanel({
    super.key,
    required this.clinicId,
    required this.patientId,
  });

  @override
  State<NodeRewardProgressPanel> createState() =>
      _NodeRewardProgressPanelState();
}

class _NodeRewardProgressPanelState extends State<NodeRewardProgressPanel> {
  late Stream<NodeRewardProgress?> _progressStream;

  @override
  void initState() {
    super.initState();
    _updateStream();
  }

  @override
  void didUpdateWidget(covariant NodeRewardProgressPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.clinicId != oldWidget.clinicId ||
        widget.patientId != oldWidget.patientId) {
      _updateStream();
    }
  }

  void _updateStream() {
    _progressStream = const NodeRewardProgressStore().watch(
      clinicId: widget.clinicId,
      patientId: widget.patientId,
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<NodeRewardProgress?>(
      stream: _progressStream,
      builder: (context, snapshot) {
        String? status;
        final progress = snapshot.data;
        if (snapshot.hasError) {
          status = 'Rewards unavailable: ${snapshot.error}';
        } else if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          status = 'Loading rewards...';
        } else if (progress == null) {
          status = 'No device reward totals synced yet';
        }

        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Recovery rewards',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 5),
                if (status != null)
                  Text(status, style: Theme.of(context).textTheme.bodySmall)
                else
                  Wrap(
                    spacing: 14,
                    runSpacing: 5,
                    children: [
                      _stat(Icons.stars_outlined, 'Tokens', progress!.tokens),
                      _stat(Icons.local_fire_department_outlined,
                          'Current streak', progress.currentStreak),
                      _stat(Icons.emoji_events_outlined,
                          'Best streak', progress.bestStreak),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _stat(IconData icon, String label, int value) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 4),
          Text('$label: $value'),
        ],
      );
}
