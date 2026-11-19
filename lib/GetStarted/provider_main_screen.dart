import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../HomePage/calendar_widg.dart';
import '../LoginComp/logic/provider/provider_cubit.dart';
import '../LoginComp/logic/provider/provider_state.dart';
import '../LoginComp/routing/routes.dart';
import '../Bluetooth/bluetooth_trial.dart';
import '../models/counseling_question.dart';
import '../models/medication_schedule.dart';
import '../models/prompt_schedule.dart';
import 'provider_program_editor_screen.dart';
import '../Bluetooth/node_ble_file_transfer_service.dart';
import '../Bluetooth/recovery_program_file_formatter.dart';
import 'provider_patient_invite_button.dart';
import '../Rewards/node_reward_progress.dart';

class ProviderMainScreen extends StatefulWidget {
  final String? clinicCode;

  const ProviderMainScreen({super.key, this.clinicCode});

  @override
  State<ProviderMainScreen> createState() => _ProviderMainScreenState();
}

class _ProviderMainScreenState extends State<ProviderMainScreen> {
  int _calendarRefreshToken = 0;
  bool _sending = false;

  Future<void> _showCreatePatientDialog() async {
    final formKey = GlobalKey<FormState>();

    String displayName = '';
    String deviceId = '';

    final shouldCreate = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Create New Patient'),
          content: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    autofocus: true,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Patient name',
                      hintText: 'Enter the patient name',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      displayName = value.trim();
                    },
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Enter the patient name.';
                      }

                      return null;
                    },
                  ),
                  SizedBox(height: 12.h),
                  TextFormField(
                    decoration: const InputDecoration(
                      labelText: 'Device ID',
                      hintText: 'Optional',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) {
                      deviceId = value.trim();
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext, false);
              },
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (formKey.currentState?.validate() != true) {
                  return;
                }

                Navigator.pop(dialogContext, true);
              },
              child: const Text('Create'),
            ),
          ],
        );
      },
    );

    if (shouldCreate != true || !mounted) {
      return;
    }

    try {
      debugPrint(
        'PROVIDER UI: Creating patient '
        'name=$displayName device=$deviceId',
      );

      await context.read<ProviderCubit>().createPatient(
            displayName: displayName,
            deviceId: deviceId,
          );

      debugPrint(
        'PROVIDER UI: createPatient completed successfully '
        'name=$displayName',
      );

      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.green,
          content: Text('$displayName was created.'),
        ),
      );
    } catch (error, stackTrace) {
      debugPrint(
        'PROVIDER CREATE PATIENT ERROR: '
        '${error.runtimeType}: $error',
      );

      debugPrintStack(
        stackTrace: stackTrace,
      );

      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red,
          content: Text(
            'Could not create patient: $error',
          ),
        ),
      );
    }
  }

  void _showBluetoothDialog() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Bluetooth Connection'),
          content: const Text('Pair a device to configure or view data.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.of(context).pop();
                await _navigateToScanner();
              },
              child: const Text('Pair Device'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _navigateToScanner() async {
    final providerCubit = context.read<ProviderCubit>();

    final device = await Navigator.push<BluetoothDevice>(
      context,
      MaterialPageRoute(
        builder: (_) => BlocProvider.value(
          value: providerCubit,
          child: const BLEScannerWidget(),
        ),
      ),
    );

    if (!mounted || device == null) {
      return;
    }

    await _sendSelectedPatientProgram(device);
  }

  bool _isPromptActiveOnDate(
    CounselingQuestion prompt,
    DateTime day,
    DateTime fallbackStartDate,
  ) {
    return PromptSchedule.isActive(
      prompt,
      day,
      fallbackStartDate: fallbackStartDate,
    );
  }

  Future<void> _sendSelectedPatientProgram(
    BluetoothDevice device,
  ) async {
    if (_sending) return;
    final state = context.read<ProviderCubit>().state;
    final selectedPatient = state.selectedUser;

    if (selectedPatient == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Select a patient before configuring NODE.',
          ),
        ),
      );
      return;
    }

    final today = DateTime.now();

    final patientStartDate = selectedPatient.startDate ?? today;

    final activePrompts = state.selectedPrompts.where(
      (prompt) {
        return _isPromptActiveOnDate(
          prompt,
          today,
          patientStartDate,
        );
      },
    ).toList();

    debugPrint(
      'PROVIDER BLE: Prompt filtering '
      'total=${state.selectedPrompts.length} '
      'activeToday=${activePrompts.length}',
    );

    for (final prompt in activePrompts) {
      debugPrint(
        'PROVIDER BLE: Active prompt '
        '"${prompt.prompt}" '
        'start=${prompt.startDate} '
        'days=${prompt.numberOfDays}',
      );
    }

    if (state.selectedMedications.isEmpty && activePrompts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The selected patient has no active recovery program today.',
          ),
        ),
      );
      return;
    }

    final String fileContent;
    try {
      final clinicId = context.read<ProviderCubit>().activeClinicId;
      if (clinicId == null) {
        throw StateError('No clinic selected for programming.');
      }
      // Fetch from the server rather than using a potentially stale UI/cache.
      final rewards = await const NodeRewardProgressStore().loadForProgramming(
        clinicId: clinicId,
        patientId: selectedPatient.id,
      );
      if (!mounted) return;
      if (context.read<ProviderCubit>().state.selectedUser?.id !=
          selectedPatient.id) {
        throw StateError('Patient changed during device programming. Try again.');
      }
      fileContent = RecoveryProgramFileFormatter.build(
        medications: state.selectedMedications,
        prompts: activePrompts,
        generatedAt: today,
        fallbackStartDate: patientStartDate,
        rewardProgress: rewards,
      );
    } catch (error, stackTrace) {
      debugPrint('PROVIDER BLE: Could not prepare safe transfer: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error is MedicationScheduleException
              ? error.message
              : 'Reward balance not verified; nothing was sent: $error'),
        ));
      }
      return;
    }

    debugPrint(
      'PROVIDER BLE: Sending program '
      'patient=${selectedPatient.id} '
      'medications=${state.selectedMedications.length} '
      'prompts=${activePrompts.length} '
      'device=${device.remoteId}',
    );

    debugPrint(
      '========== PROGRAM SENT TO NODE ==========\n'
      '$fileContent'
      '==========================================',
    );

    setState(() => _sending = true);
    try {
      await const NodeBleFileTransferService().send(
        device: device,
        fileContents: fileContent,
      );

      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.green,
          content: Text(
            '${selectedPatient.displayName}: active program sent to NODE. '
            'Future and expired prompts were not sent. Reprogram when a future prompt starts.',
          ),
        ),
      );

      setState(() => _calendarRefreshToken++);
    } catch (error, stackTrace) {
      debugPrint('PROVIDER BLE ERROR: $error');
      debugPrintStack(stackTrace: stackTrace);

      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red,
          content: Text(
            'Could not configure NODE: $error',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          "Provider Dashboard",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.bluetooth),
            color: FlutterBluePlus.connectedDevices.isNotEmpty
                ? Colors.blue
                : Colors.grey,
            onPressed: _sending
                ? null
                : () async {
                    final connectedDevices = FlutterBluePlus.connectedDevices;

                    if (connectedDevices.isEmpty) {
                      _showBluetoothDialog();
                      return;
                    }

                    await _sendSelectedPatientProgram(
                      connectedDevices.first,
                    );
                  },
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: () {
              Navigator.pushNamedAndRemoveUntil(
                context,
                Routes.loginScreen,
                (route) => false,
              );
            },
          ),
        ],
      ),
      body: Padding(
        padding: EdgeInsets.all(16.w),
        child: BlocBuilder<ProviderCubit, ProviderState>(
          builder: (context, state) {
            final users = state.users;
            final selectedUser = state.selectedUser;
            final clinicId = context.read<ProviderCubit>().activeClinicId;

            final selectedUserId = selectedUser != null &&
                    users.any((user) => user.id == selectedUser.id)
                ? selectedUser.id
                : null;

            debugPrint(
              'PROVIDER MAIN BUILD: '
              'patient=${selectedUser?.id} '
              'medications=${state.selectedMedications.length} '
              'prompts=${state.selectedPrompts.length}',
            );

            if (state.loading) {
              return const Center(
                child: CircularProgressIndicator(),
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ---------------------------------------------------------
                // PATIENT DROPDOWN
                // ---------------------------------------------------------
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Patient',
                    prefixIcon: Icon(Icons.person_outline),
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: selectedUserId,
                      isExpanded: true,
                      hint: Text(
                        users.isEmpty ? 'No patients yet' : 'Select a patient',
                      ),

                      // This controls how the selected patient is displayed
                      // while the dropdown is CLOSED.
                      selectedItemBuilder: (context) {
                        return users.map((user) {
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                user.displayName,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          );
                        }).toList();
                      },

                      // This controls the entries while the dropdown is OPEN.
                      items: users.map((user) {
                        return DropdownMenuItem<String>(
                          value: user.id,
                          child: Text(
                            user.displayName,
                          ),
                        );
                      }).toList(),

                      onChanged: users.isEmpty
                          ? null
                          : (patientId) {
                              if (patientId == null) {
                                return;
                              }

                              final patient = users.firstWhere(
                                (user) => user.id == patientId,
                              );

                              debugPrint(
                                'PROVIDER MAIN: Selected patient '
                                'id=${patient.id} '
                                'name=${patient.displayName}',
                              );

                              context.read<ProviderCubit>().selectUser(patient);
                            },
                    ),
                  ),
                ),

                SizedBox(height: 12.h),

                // ---------------------------------------------------------
                // PATIENT ACTIONS
                // ---------------------------------------------------------
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _showCreatePatientDialog,
                        icon: const Icon(
                          Icons.person_add_alt_1,
                        ),
                        label: const Text(
                          'Create Patient',
                        ),
                      ),
                    ),
                    if (selectedUser != null) ...[
                      SizedBox(width: 12.w),
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(
                            Icons.edit_note,
                          ),
                          label: const Text(
                            'View or Edit Full Program',
                          ),
                          onPressed: () {
                            final providerCubit = context.read<ProviderCubit>();

                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => BlocProvider.value(
                                  value: providerCubit,
                                  child: const ProviderProgramEditorScreen(),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),

                if (selectedUser != null) ...[
                  SizedBox(height: 8.h),
                  SizedBox(
                    width: double.infinity,
                    child: ProviderPatientInviteButton(
                      clinicId: widget.clinicCode ?? 'demo-clinic',
                      patientId: selectedUser.id,
                      patientDisplayName: selectedUser.displayName,
                    ),
                  ),
                ],

                if (selectedUser != null && clinicId != null) ...[
                  NodeRewardProgressPanel(
                    key: ValueKey('rewards:$clinicId/${selectedUser.id}'),
                    clinicId: clinicId,
                    patientId: selectedUser.id,
                  ),
                  SizedBox(height: 8.h),
                ],
                SizedBox(height: 16.h),

                // ---------------------------------------------------------
                // CALENDAR
                // ---------------------------------------------------------
                Expanded(
                  child: selectedUser == null
                      ? Center(
                          child: Text(
                            users.isEmpty
                                ? 'Create your first patient to begin.'
                                : 'Select a patient above.',
                            textAlign: TextAlign.center,
                          ),
                        )
                      : CalendarWidget(
                          key: ValueKey(
                              'provider:$clinicId:${selectedUser.id}'),
                          bluetoothRefreshToken: _calendarRefreshToken,
                          dataOwnerId: clinicId == null
                              ? selectedUser.id
                              : '$clinicId/${selectedUser.id}',
                          prompts: state.selectedPrompts,
                          medications: state.selectedMedications,
                          StartDate: selectedUser.startDate ?? DateTime.now(),
                          externalRecoveryProgress: state.recoveryMap,
                          useLocalRecoveryCache: false,
                          showProgramActions: false,
                          onRewardProgressReceived: (progress) {
                            if (clinicId == null) {
                              throw StateError('No active provider clinic.');
                            }
                            return const NodeRewardProgressStore().syncFromDevice(
                              clinicId: clinicId,
                              patientId: selectedUser.id,
                              progress: progress,
                            );
                          },
                          onRecoveryProgressReceived: (date, entries) {
                            return context
                                .read<ProviderCubit>()
                                .saveRecoveryProgress(
                                  date: date,
                                  entries: entries,
                                );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
