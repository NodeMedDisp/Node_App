import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:table_calendar/table_calendar.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:hive/hive.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../GetStarted/enter_counseling_data.dart';
import '../GetStarted/enter_medication_data.dart';
import '../GetStarted/get_started.dart';
import '../LoginComp/logic/provider/provider_cubit.dart';
import '../LoginComp/theming/styles.dart';
import '../LoginComp/theming/colors.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:path_provider/path_provider.dart';
import '../models/medication.dart';
import '../models/counseling_question.dart';
import '../Rewards/node_reward_progress.dart';

class CalendarWidget extends StatefulWidget {
  final List<CounselingQuestion> prompts;
  final List<Medication> medications;
  final DateTime StartDate;
  final DateTime? externalFocusDay;
  final Map<DateTime, List<Map<String, dynamic>>>? externalRecoveryProgress;

  /// Identifies whose data is currently being displayed.
  /// For provider mode this is the selected Firestore patient ID.
  final String? dataOwnerId;
  final int bluetoothRefreshToken;

  /// Whether this device should retain a local copy of recovery activity.
  final bool useLocalRecoveryCache;

  /// Legacy setup/editor controls are disabled for both patient and provider
  /// dashboards. Provider programming remains in ProviderMainScreen.
  final bool showProgramActions;

  /// Called once for each newly parsed NODE recovery entry.
  final Future<void> Function(
    DateTime date,
    List<Map<String, dynamic>> entries,
  )? onRecoveryProgressReceived;

  /// Called when NODE sends a complete reward-state snapshot in its log.
  final Future<void> Function(NodeRewardProgress progress)?
      onRewardProgressReceived;

  const CalendarWidget({
    super.key,
    required this.prompts,
    required this.medications,
    required this.StartDate,
    this.externalFocusDay,
    this.externalRecoveryProgress,
    this.dataOwnerId,
    this.bluetoothRefreshToken = 0,
    this.useLocalRecoveryCache = true,
    this.showProgramActions = false,
    this.onRecoveryProgressReceived,
    this.onRewardProgressReceived,
  });

  @override
  CalendarWidgetState createState() => CalendarWidgetState();
}

class CalendarWidgetState extends State<CalendarWidget> {
  late DateTime _focusedDay;
  late DateTime _selectedDay;
  bool isBluetoothConnected = false;
  BluetoothCharacteristic? fileCharacteristic;
  StreamSubscription<List<int>>? _bleValueSubscription;
  String fileContent = "";
  int _lastReportedRewardRevision = -1;

  Map<DateTime, List<Map<String, dynamic>>> recoveryProgress = {};

  String _formatProgressEntry(Map<String, dynamic> entry) {
    switch (entry["type"]) {
      case "medication":
        return "Medication Taken: ${entry["time"]}";
      case "prompt":
        return "${entry["question"]}\nResponse: ${entry["response"]}";
      default:
        return entry.toString();
    }
  }

  bool _hasRewardsForDay(DateTime day) {
    final promptHasReward = _getPromptsForDay(day).any(
      (prompt) => prompt.streakEnabled || prompt.tokenEnabled,
    );

    final medicationHasReward = _getMedicationsForDay(day).any(
      (medication) => medication.streakEnabled || medication.tokenEnabled,
    );

    return promptHasReward || medicationHasReward;
  }

  Widget _calendarDayContent(
    DateTime day,
    Color textColor,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: Text(
            '${day.day}',
            style: TextStyle(color: textColor),
          ),
        ),
        if (_hasRewardsForDay(day))
          Positioned(
            right: 3,
            bottom: 2,
            child: Icon(
              Icons.stars,
              size: 11,
              color: Colors.amber.shade700,
            ),
          ),
      ],
    );
  }

  List<Widget> _rewardChips({
    required bool streakEnabled,
    required String streakTitle,
    required String streakThreshold,
    required bool tokenEnabled,
    required String tokenTitle,
    required String tokenThreshold,
    required int tokenQuantity,
  }) {
    final chips = <Widget>[];

    if (streakEnabled) {
      final title = streakTitle.trim().isEmpty ? 'Streak' : streakTitle.trim();

      chips.add(
        Tooltip(
          message: 'Streak threshold: $streakThreshold',
          child: Chip(
            avatar: const Icon(
              Icons.local_fire_department,
              size: 15,
            ),
            label: Text(
              title,
              style: TextStyle(fontSize: 10.sp),
            ),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      );
    }

    if (tokenEnabled) {
      final title = tokenTitle.trim().isEmpty ? 'Token' : tokenTitle.trim();

      chips.add(
        Tooltip(
          message: 'Token threshold: $tokenThreshold',
          child: Chip(
            avatar: const Icon(
              Icons.monetization_on,
              size: 15,
            ),
            label: Text(
              '$tokenQuantity × $title',
              style: TextStyle(fontSize: 10.sp),
            ),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      );
    }

    return chips;
  }

  String _rewardDetails({
    required bool streakEnabled,
    required String streakTitle,
    required String streakThreshold,
    required bool tokenEnabled,
    required String tokenTitle,
    required String tokenThreshold,
    required int tokenQuantity,
  }) {
    final lines = <String>[];

    if (streakEnabled) {
      lines.add(
        'Streak: '
        '${streakTitle.trim().isEmpty ? 'Enabled' : streakTitle.trim()}',
      );
      lines.add(
        'Streak threshold: '
        '${streakThreshold.trim().isEmpty ? 'None' : streakThreshold.trim()}',
      );
    }

    if (tokenEnabled) {
      lines.add(
        'Token: '
        '${tokenTitle.trim().isEmpty ? 'Enabled' : tokenTitle.trim()}',
      );
      lines.add(
        'Token threshold: '
        '${tokenThreshold.trim().isEmpty ? 'None' : tokenThreshold.trim()}',
      );
      lines.add('Token quantity: $tokenQuantity');
    }

    if (lines.isEmpty) {
      return 'Rewards: None';
    }

    return 'Rewards:\n${lines.join('\n')}';
  }

  @override
  void dispose() {
    _bleValueSubscription?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();

    // Default the visible month and selected date to today, not plan start.
    _focusedDay = widget.externalFocusDay ?? DateTime.now();
    _selectedDay = _focusedDay;

    if (widget.useLocalRecoveryCache) {
      _loadRecoveryProgress();
    }

    if (widget.externalRecoveryProgress != null) {
      recoveryProgress = {
        ...recoveryProgress,
        ...widget.externalRecoveryProgress!,
      };
    }

    checkBluetoothConnection();
  }

  @override
  void didUpdateWidget(covariant CalendarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);

    final patientChanged = oldWidget.dataOwnerId != widget.dataOwnerId;

    final recoveryChanged =
        oldWidget.externalRecoveryProgress != widget.externalRecoveryProgress;

    final bluetoothRefreshRequested =
        oldWidget.bluetoothRefreshToken != widget.bluetoothRefreshToken;

    if (bluetoothRefreshRequested) {
      unawaited(checkBluetoothConnection());
    }

    if (patientChanged) {
      fileContent = '';
      _lastReportedRewardRevision = -1;
      debugPrint(
        'CALENDAR: Data owner changed '
        '${oldWidget.dataOwnerId} -> ${widget.dataOwnerId}',
      );

      _focusedDay = widget.externalFocusDay ?? DateTime.now();

      _selectedDay = _focusedDay;

      // Clear the previous patient's recovery data.
      recoveryProgress.clear();

      // Load this owner's isolated local recovery cache before merging cloud
      // data. This prevents one signed-in patient from seeing another account's
      // local NODE history on a shared phone.
      if (widget.useLocalRecoveryCache) {
        _loadRecoveryProgress();
      }

      // Load the newly selected patient's cloud recovery data.
      if (widget.externalRecoveryProgress != null) {
        recoveryProgress.addAll(
          widget.externalRecoveryProgress!,
        );
      }

      debugPrint(
        'CALENDAR: Loaded recovery after patient change '
        'owner=${widget.dataOwnerId} '
        'days=${recoveryProgress.length}',
      );

      return;
    }

    // Same patient, but Firestore sent updated recovery data.
    if (recoveryChanged) {
      recoveryProgress = {
        ...?widget.externalRecoveryProgress,
      };

      debugPrint(
        'CALENDAR: Cloud recovery updated '
        'owner=${widget.dataOwnerId} '
        'days=${recoveryProgress.length}',
      );
    }
  }

  void focusOn(DateTime day) {
    setState(() {
      _selectedDay = day;
      _focusedDay = day;
    });
  }

  List<CounselingQuestion> _getPromptsForDay(DateTime day) {
    return widget.prompts.where((prompt) {
      final numberOfDays = prompt.numberOfDays;
      final activityStart = prompt.startDate ?? widget.StartDate;
      final activityEnd = activityStart.add(Duration(days: numberOfDays - 1));

      final normalizedDay = DateTime(day.year, day.month, day.day);
      final normalizedStart =
          DateTime(activityStart.year, activityStart.month, activityStart.day);
      final normalizedEnd =
          DateTime(activityEnd.year, activityEnd.month, activityEnd.day);

      return normalizedDay
              .isAfter(normalizedStart.subtract(const Duration(days: 1))) &&
          normalizedDay.isBefore(normalizedEnd.add(const Duration(days: 1)));
    }).toList();
  }

  List<Medication> _getMedicationsForDay(DateTime day) {
    return widget.medications.where((medication) {
      final numDays = medication.numDays;
      if (numDays == 0) return false;

      final medicationStartDay = medication.startDate ?? widget.StartDate;
      final lastMedicationDay =
          medicationStartDay.add(Duration(days: numDays - 1));

      final normalizedDay = DateTime(day.year, day.month, day.day);
      final normalizedStart = DateTime(medicationStartDay.year,
          medicationStartDay.month, medicationStartDay.day);
      final normalizedEnd = DateTime(lastMedicationDay.year,
          lastMedicationDay.month, lastMedicationDay.day);

      return normalizedDay
              .isAfter(normalizedStart.subtract(const Duration(days: 1))) &&
          normalizedDay.isBefore(normalizedEnd.add(const Duration(days: 1)));
    }).toList();
  }

  bool _hasScheduledItemsForDay(DateTime day) {
    return _getPromptsForDay(day).isNotEmpty ||
        _getMedicationsForDay(day).isNotEmpty;
  }

  Future<void> checkBluetoothConnection() async {
    final List<BluetoothDevice> connectedDevices =
        FlutterBluePlus.connectedDevices;
    if (connectedDevices.isNotEmpty) {
      setState(() {
        isBluetoothConnected = true;
      });
      await _discoverServices(connectedDevices.first);
    } else {
      setState(() {
        isBluetoothConnected = false;
      });
    }
  }

  String _localRecoveryStorageKey(DateTime date) {
    final normalized = DateTime(date.year, date.month, date.day);
    final owner = widget.dataOwnerId?.trim().isNotEmpty == true
        ? widget.dataOwnerId!.trim()
        : 'local';
    return '$owner::${normalized.toIso8601String()}';
  }

  Future<void> _saveRecoveryProgress(
    DateTime date,
    List<Map<String, dynamic>> progress,
  ) async {
    if (!widget.useLocalRecoveryCache) {
      return;
    }

    final box = Hive.box<Map>('calendarData');
    final formattedDate = _localRecoveryStorageKey(date);

    final progressToSave = progress.map((entry) {
      return Map<String, dynamic>.from(entry);
    }).toList();

    await box.put(
      formattedDate,
      {
        'progress': progressToSave,
      },
    );
  }

  void _loadRecoveryProgress() {
    final box = Hive.box<Map>('calendarData');

    for (final key in box.keys) {
      try {
        final data = box.get(key);

        if (data == null || data['progress'] == null) {
          continue;
        }

        final rawKey = key.toString();
        final owner = widget.dataOwnerId?.trim().isNotEmpty == true
            ? widget.dataOwnerId!.trim()
            : 'local';
        final ownerPrefix = '$owner::';

        if (!rawKey.startsWith(ownerPrefix)) {
          continue;
        }

        final date = DateTime.parse(
          rawKey.substring(ownerPrefix.length),
        );

        final rawProgress = data['progress'];

        if (rawProgress is! List) {
          debugPrint(
            'CALENDAR: Ignoring invalid Hive progress '
            'for key=$key',
          );
          continue;
        }

        final progress = rawProgress
            .map<Map<String, dynamic>>(
              (entry) {
                if (entry is Map) {
                  return Map<String, dynamic>.from(
                    entry,
                  );
                }

                return <String, dynamic>{};
              },
            )
            .where(
              (entry) => entry.isNotEmpty,
            )
            .toList();

        recoveryProgress[date] = progress;

        debugPrint(
          'CALENDAR: Loaded local recovery '
          'date=$date entries=${progress.length}',
        );
      } catch (error) {
        debugPrint(
          'CALENDAR: Could not load Hive recovery '
          'key=$key error=$error',
        );
      }
    }
  }

  Future<void> _discoverServices(BluetoothDevice device) async {
    List<BluetoothService> services = await device.discoverServices();
    for (var service in services) {
      for (var characteristic in service.characteristics) {
        if (characteristic.properties.notify) {
          await characteristic.setNotifyValue(true);
          await _bleValueSubscription?.cancel();
          _bleValueSubscription = characteristic.lastValueStream.listen(
            (data) {
              _handleFileData(data);
            },
          );
        }
      }
    }
  }

  void _handleFileData(List<int> data) {
    setState(() {
      String chunk = utf8.decode(data);
      fileContent += chunk;
      _parseProgressData(fileContent.replaceAll('EOF', ''));
      _writeRecoveryDataFile(fileContent);
    });
  }

  void _parseProgressData(String progressData) {
    final rewards = NodeRewardProgress.fromDeviceLog(progressData);
    final rewardCallback = widget.onRewardProgressReceived;
    if (rewards != null &&
        rewardCallback != null &&
        rewards.revision > _lastReportedRewardRevision) {
      final revision = rewards.revision;
      _lastReportedRewardRevision = revision;
      unawaited(rewardCallback(rewards).catchError(
        (Object error, StackTrace stackTrace) {
          if (_lastReportedRewardRevision == revision) {
            _lastReportedRewardRevision = revision - 1;
          }
          debugPrint('CALENDAR: Could not sync reward totals: $error');
          debugPrintStack(stackTrace: stackTrace);
        },
      ));
    }

    final lines = progressData.split('\n');
    DateTime? currentDate;
    for (String rawLine in lines) {
      final line = rawLine.trim();
      if (line.startsWith("Date:")) {
        final dateString = line.substring(5).trim();
        final parsedDate = DateTime.tryParse(dateString);
        if (parsedDate == null) {
          debugPrint(
            'CALENDAR: Ignoring invalid NODE date: $dateString',
          );
          currentDate = null;
          continue;
        }
        if (parsedDate.year < 2000) {
          debugPrint(
            'CALENDAR: Ignoring uninitialized NODE date: '
            '$dateString',
          );
          currentDate = null;
          continue;
        }
        currentDate = parsedDate;
        continue;
      }
      if (currentDate == null || line.isEmpty) continue;
      final normalizedDate =
          DateTime(currentDate.year, currentDate.month, currentDate.day);
      final existing = recoveryProgress[normalizedDate] ?? [];
      Map<String, dynamic>? parsedEntry;
      if (line.startsWith("Medication Taken:")) {
        final time = line.replaceFirst("Medication Taken:", "").trim();
        parsedEntry = {"type": "medication", "time": time};
      } else if (line.startsWith("Prompt:")) {
        final withoutPrefix = line.replaceFirst("Prompt:", "").trim();
        final parts = withoutPrefix.split("Response:");
        final question = parts[0].trim();
        final response = parts.length > 1 ? parts[1].trim() : "";
        parsedEntry = {
          "type": "prompt",
          "question": question,
          "response": response
        };
      }
      if (parsedEntry != null) {
        if (!existing.any(
          (entry) => mapEquals(entry, parsedEntry),
        )) {
          recoveryProgress
              .putIfAbsent(
                normalizedDate,
                () => [],
              )
              .add(parsedEntry);

          // Keep the local Hive cache.
          _saveRecoveryProgress(
            normalizedDate,
            recoveryProgress[normalizedDate]!,
          );

          final cloudSave = widget.onRecoveryProgressReceived;
          if (cloudSave != null) {
            unawaited(
              cloudSave(
                normalizedDate,
                [Map<String, dynamic>.from(parsedEntry)],
              ).catchError((Object error, StackTrace stackTrace) {
                debugPrint(
                  'CALENDAR: Cloud recovery save failed: $error',
                );
                debugPrintStack(stackTrace: stackTrace);
              }),
            );
          }
        }
      }
    }
  }

  List<Map<String, dynamic>> _getRecoveryProgressForDay(DateTime day) {
    final normalizedDate = DateTime(day.year, day.month, day.day);
    if (recoveryProgress.containsKey(normalizedDate)) {
      return recoveryProgress[normalizedDate]!.toSet().toList();
    }
    return [];
  }

  @override
  Widget build(BuildContext context) {
    debugPrint(
      'CALENDAR BUILD: '
      'owner=${widget.dataOwnerId} '
      'medications=${widget.medications.length} '
      'prompts=${widget.prompts.length}',
    );

    final promptsForDay = _getPromptsForDay(_selectedDay);
    final medicationsForDay = _getMedicationsForDay(_selectedDay);
    final recoveryProgressForDay = _getRecoveryProgressForDay(_selectedDay);

    return Scaffold(
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.showProgramActions) ...[
                Wrap(
                  spacing: 2,
                  runSpacing: 10,
                  children: [
                    ElevatedButton(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const GetStartedPage()),
                        );
                      },
                      child: const Text('Go to Setup'),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        ProviderCubit? cubit;
                        try {
                          cubit = context.read<ProviderCubit>();
                        } catch (_) {}

                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => cubit != null
                                ? BlocProvider.value(
                                    value: cubit,
                                    child: const EnterPrescriptionData())
                                : const EnterPrescriptionData(),
                          ),
                        );
                      },
                      child: const Text('Medications'),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        ProviderCubit? cubit;
                        try {
                          cubit = context.read<ProviderCubit>();
                        } catch (_) {}

                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => cubit != null
                                ? BlocProvider.value(
                                    value: cubit,
                                    child: const EnterCounselingPrompts(
                                        medications: <Medication>[]))
                                : const EnterCounselingPrompts(
                                    medications: <Medication>[]),
                          ),
                        );
                      },
                      child: const Text(
                        'Counseling',
                        textAlign: TextAlign.center,
                        softWrap: true,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
              ],
              TableCalendar(
                firstDay: DateTime(2020, 01, 01),
                lastDay: DateTime(2050, 12, 31),
                focusedDay: _focusedDay,
                selectedDayPredicate: (day) => isSameDay(_selectedDay, day),
                onDaySelected: (selectedDay, focusedDay) {
                  setState(() {
                    _selectedDay = selectedDay;
                    _focusedDay = focusedDay;
                  });
                },
                calendarFormat: CalendarFormat.month,
                availableCalendarFormats: const {CalendarFormat.month: 'Month'},
                calendarBuilders: CalendarBuilders(
                  todayBuilder: (context, day, focusedDay) {
                    final normalizedDate =
                        DateTime(day.year, day.month, day.day);

                    final hasRecovery =
                        recoveryProgress[normalizedDate]?.isNotEmpty ?? false;

                    final hasScheduled =
                        _hasScheduledItemsForDay(normalizedDate);

                    return Container(
                      decoration: BoxDecoration(
                        color: hasRecovery
                            ? ColorsManager.mainGreen.withValues(alpha: 0.5)
                            : ColorsManager.mainBlue.withValues(alpha: 0.5),
                        border: hasScheduled && !hasRecovery
                            ? Border.all(
                                color: Colors.purple.withValues(alpha: 0.8),
                                width: 2.0,
                              )
                            : null,
                        shape: BoxShape.circle,
                      ),
                      child: _calendarDayContent(
                        day,
                        Colors.white,
                      ),
                    );
                  },
                  defaultBuilder: (context, day, focusedDay) {
                    final normalizedDate =
                        DateTime(day.year, day.month, day.day);

                    final hasRecovery =
                        recoveryProgress[normalizedDate]?.isNotEmpty ?? false;

                    final hasScheduled =
                        _hasScheduledItemsForDay(normalizedDate);

                    if (hasRecovery) {
                      return Container(
                        decoration: BoxDecoration(
                          color: ColorsManager.mainGreen.withValues(alpha: 0.5),
                          shape: BoxShape.circle,
                        ),
                        child: _calendarDayContent(
                          day,
                          Colors.white,
                        ),
                      );
                    }

                    if (hasScheduled) {
                      return Container(
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Colors.purple.withValues(alpha: 0.8),
                            width: 2.0,
                          ),
                          shape: BoxShape.circle,
                        ),
                        child: _calendarDayContent(
                          day,
                          Colors.black,
                        ),
                      );
                    }

                    return null;
                  },
                  selectedBuilder: (context, day, focusedDay) {
                    final normalizedDate =
                        DateTime(day.year, day.month, day.day);

                    final hasRecovery =
                        recoveryProgress[normalizedDate]?.isNotEmpty ?? false;

                    final hasScheduled =
                        _hasScheduledItemsForDay(normalizedDate);

                    return Container(
                      decoration: BoxDecoration(
                        color: hasRecovery
                            ? ColorsManager.mainGreen
                            : ColorsManager.mainBlue,
                        border: hasScheduled && !hasRecovery
                            ? Border.all(
                                color: Colors.purple,
                                width: 2.0,
                              )
                            : null,
                        shape: BoxShape.circle,
                      ),
                      child: _calendarDayContent(
                        day,
                        Colors.white,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 20),
              if (recoveryProgressForDay.isNotEmpty) ...[
                Center(
                  child: Text(
                    "Recovery Progress",
                    style: TextStyles.font14Blue400Weight,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 10),
                Center(
                  child: Wrap(
                    spacing: 10.0,
                    runSpacing: 10.0,
                    children: recoveryProgressForDay.map((progress) {
                      return Container(
                        width: (MediaQuery.of(context).size.width - 40) / 3,
                        padding: const EdgeInsets.all(8.0),
                        decoration: BoxDecoration(
                          color: ColorsManager.mainBlue.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(8.0),
                        ),
                        child: Center(
                          child: Text(
                            _formatProgressEntry(progress),
                            style: TextStyle(fontSize: 14.sp),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 20),
              ],
              if (promptsForDay.isNotEmpty) ...[
                Center(
                  child: Text(
                    "Prompts",
                    style: TextStyles.font14Blue400Weight,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 10),
                Center(
                  child: Wrap(
                    spacing: 10.0,
                    runSpacing: 10.0,
                    children: promptsForDay.map((prompt) {
                      return GestureDetector(
                        onTap: () => _showPromptDetails(context, prompt),
                        child: Container(
                          width: (MediaQuery.of(context).size.width - 40) / 3,
                          padding: const EdgeInsets.all(8.0),
                          decoration: BoxDecoration(
                            color:
                                ColorsManager.mainBlue.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(8.0),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                prompt.prompt,
                                style: TextStyle(fontSize: 14.sp),
                                textAlign: TextAlign.center,
                              ),
                              if (prompt.streakEnabled ||
                                  prompt.tokenEnabled) ...[
                                SizedBox(height: 6.h),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 4,
                                  runSpacing: 4,
                                  children: _rewardChips(
                                    streakEnabled: prompt.streakEnabled,
                                    streakTitle: prompt.streakTitle,
                                    streakThreshold: prompt.streakThreshold,
                                    tokenEnabled: prompt.tokenEnabled,
                                    tokenTitle: prompt.tokenTitle,
                                    tokenThreshold: prompt.tokenThreshold,
                                    tokenQuantity: prompt.tokenQuantity,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 20),
              ],
              if (medicationsForDay.isNotEmpty) ...[
                Center(
                  child: Text(
                    "Medications",
                    style: TextStyles.font14Blue400Weight,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 10),
                Center(
                  child: Wrap(
                    spacing: 10.0,
                    runSpacing: 10.0,
                    children: medicationsForDay.map((medication) {
                      return GestureDetector(
                        onTap: () =>
                            _showMedicationDetails(context, medication),
                        child: Container(
                          width: (MediaQuery.of(context).size.width - 40) / 3,
                          padding: const EdgeInsets.all(8.0),
                          decoration: BoxDecoration(
                            color:
                                ColorsManager.mainBlue.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(8.0),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                medication.name,
                                style: TextStyle(fontSize: 14.sp),
                                textAlign: TextAlign.center,
                              ),
                              if (medication.streakEnabled ||
                                  medication.tokenEnabled) ...[
                                SizedBox(height: 6.h),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 4,
                                  runSpacing: 4,
                                  children: _rewardChips(
                                    streakEnabled: medication.streakEnabled,
                                    streakTitle: medication.streakTitle,
                                    streakThreshold: medication.streakThreshold,
                                    tokenEnabled: medication.tokenEnabled,
                                    tokenTitle: medication.tokenTitle,
                                    tokenThreshold: medication.tokenThreshold,
                                    tokenQuantity: medication.tokenQuantity,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _showPromptDetails(BuildContext context, CounselingQuestion prompt) {
    final rawOptions = prompt.options;
    String options;
    if (rawOptions is List<Map<String, dynamic>>) {
      options = rawOptions.map((e) => e.toString()).join(', ');
    } else if (rawOptions is List<String>) {
      options = rawOptions.join(', ');
    } else if (rawOptions is List) {
      options = rawOptions.map((e) => e.toString()).join(', ');
    } else {
      options = 'No options';
    }
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(prompt.prompt),
          content: Text(
            "Required Response: ${prompt.resReq}\n"
            "Response Options: $options\n"
            "Duration: ${prompt.numberOfDays} day(s)\n\n"
            "${_rewardDetails(
              streakEnabled: prompt.streakEnabled,
              streakTitle: prompt.streakTitle,
              streakThreshold: prompt.streakThreshold,
              tokenEnabled: prompt.tokenEnabled,
              tokenTitle: prompt.tokenTitle,
              tokenThreshold: prompt.tokenThreshold,
              tokenQuantity: prompt.tokenQuantity,
            )}",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text("Close"),
            ),
          ],
        );
      },
    );
  }

  void _showMedicationDetails(BuildContext context, Medication medication) {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(medication.name),
          content: Text(
            "Frequency: ${medication.frequency}\n"
            "Dose: ${medication.dose}\n"
            "Times: ${medication.times}\n"
            "Duration: ${medication.numDays} day(s)\n\n"
            "${_rewardDetails(
              streakEnabled: medication.streakEnabled,
              streakTitle: medication.streakTitle,
              streakThreshold: medication.streakThreshold,
              tokenEnabled: medication.tokenEnabled,
              tokenTitle: medication.tokenTitle,
              tokenThreshold: medication.tokenThreshold,
              tokenQuantity: medication.tokenQuantity,
            )}",
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
              },
              child: const Text("Close"),
            ),
          ],
        );
      },
    );
  }
}

Future<File> _getRecoveryDataFile() async {
  final directory = await getApplicationDocumentsDirectory();
  return File('${directory.path}/recovery_data.txt');
}

Future<void> _writeRecoveryDataFile(String content) async {
  try {
    final file = await _getRecoveryDataFile();
    await file.writeAsString(content);
  } catch (e) {
    print("Error writing file: $e");
  }
}
