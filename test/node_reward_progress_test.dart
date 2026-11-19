import 'package:flutter_test/flutter_test.dart';
import '../lib/Rewards/node_reward_progress.dart';
import '../lib/Bluetooth/recovery_program_file_formatter.dart';
import '../lib/models/medication.dart';

void main() {
  test('reward record is preserved by the programming format', () {
    const progress = NodeRewardProgress(
      revision: 12,
      tokens: 25,
      currentStreak: 3,
      bestStreak: 7,
    );
    expect(progress.toWireLine(),
        'Reward State: revision=12 tokens=25 streak=3 best=7');
    final parsed = NodeRewardProgress.fromDeviceLog(
        'Date: 2026-11-18\n${progress.toWireLine()}\nEOF\n');
    expect(parsed?.revision, 12);
    expect(parsed?.tokens, 25);
    expect(parsed?.currentStreak, 3);
    expect(parsed?.bestStreak, 7);
  });

  test('programming file carries existing tokens and streaks', () {
    final wire = RecoveryProgramFileFormatter.build(
      medications: [
        Medication(
          id: 'test',
          name: 'Test',
          dose: '1 unit',
          frequency: 'Once daily',
          times: '9:00 AM',
          numDays: 2,
          startDate: DateTime(2026, 11, 19),
        ),
      ],
      prompts: const [],
      generatedAt: DateTime(2026, 11, 18),
      rewardProgress: const NodeRewardProgress(
        revision: 12, tokens: 25, currentStreak: 3, bestStreak: 7,
      ),
    );
    expect(wire, contains('Reward State: revision=12 tokens=25 streak=3 best=7\n'));
    expect(wire, contains('Medication: Test\n'));
  });

  test('partial BLE line cannot be uploaded as a completed snapshot', () {
    expect(NodeRewardProgress.fromDeviceLog(
        'Date: 2026-11-18\nReward State: revision=12 tokens=25'), isNull);
  });

  test('latest complete state wins over older repeated log entries', () {
    final parsed = NodeRewardProgress.fromDeviceLog(
      'Reward State: revision=3 tokens=4 streak=1 best=2\n'
      'Reward State: revision=4 tokens=7 streak=2 best=2\n',
    );
    expect(parsed?.revision, 4);
    expect(parsed?.tokens, 7);
  });

  test('reject logically impossible streak snapshot', () {
    expect(
      NodeRewardProgress.fromDeviceLog(
        'Reward State: revision=1 tokens=5 streak=6 best=2\n',
      ),
      isNull,
    );
  });
}
