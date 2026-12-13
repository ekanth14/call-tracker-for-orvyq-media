import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/utils/phone_formatter.dart';
import '../../view_models/calling_view_model.dart';
import 'widgets/pitch_cheat_sheet.dart';

class CallingActiveScreen extends StatefulWidget {
  const CallingActiveScreen({super.key});

  @override
  State<CallingActiveScreen> createState() => _CallingActiveScreenState();
}

class _CallingActiveScreenState extends State<CallingActiveScreen>
    with WidgetsBindingObserver {
  Timer? _timer;
  int _secondsElapsed = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTimer();
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (mounted) {
        setState(() {
          _secondsElapsed++;
        });
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // When caller finishes the phone call in native dialer and returns to app (§5.3)
    if (state == AppLifecycleState.resumed && mounted) {
      _startVerificationFlow();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _startVerificationFlow() async {
    final callingVm = context.read<CallingViewModel>();
    // STRICT PRIVACY GUARANTEE: If clocked out, NEVER read call logs or trigger detection
    if (!callingVm.isClockedIn) {
      if (mounted) {
        context.go('/dialog');
      }
      return;
    }

    if (callingVm.isDetectingCallLog) return;

    // Start native call-log detection only while clocked in
    await callingVm.detectCallLog();

    if (mounted) {
      context.go('/dialog');
    }
  }

  Future<void> _handleBack(BuildContext context) async {
    final callingVm = context.read<CallingViewModel>();
    if (callingVm.activeAttempt == null || callingVm.activeLead == null) {
      callingVm.cancelOrDiscardAttempt();
      if (context.mounted) {
        context.go('/queue');
      }
      return;
    }

    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Call Attempt?'),
        content: const Text(
          'Are you sure you want to cancel and return to the lead queue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep Calling'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Cancel Call'),
          ),
        ],
      ),
    );

    if (discard == true && context.mounted) {
      callingVm.cancelOrDiscardAttempt();
      context.go('/queue');
    }
  }

  @override
  Widget build(BuildContext context) {
    final callingVm = context.watch<CallingViewModel>();
    final lead = callingVm.activeLead;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBack(context);
      },
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          title: const Text('Call In Progress'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: 'Cancel & Return to Queue',
            onPressed: () => _handleBack(context),
          ),
          actions: [
            TextButton(
              onPressed: () => _handleBack(context),
              child: const Text(
                'Cancel',
                style: TextStyle(
                  color: AppTheme.danger,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Spacer(),

                // Pulsing calling avatar or detecting spinner
                Center(
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: 120,
                        height: 120,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: callingVm.isDetectingCallLog
                              ? AppTheme.primary.withValues(alpha: 0.15)
                              : AppTheme.success.withValues(alpha: 0.15),
                        ),
                      ),
                      Container(
                        width: 88,
                        height: 88,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: callingVm.isDetectingCallLog
                              ? AppTheme.primary
                              : AppTheme.success,
                        ),
                        child: Icon(
                          callingVm.isDetectingCallLog
                              ? Icons.sync_rounded
                              : Icons.phone_in_talk_rounded,
                          color: Colors.white,
                          size: 40,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 32),

                // Lead info
                Text(
                  lead?.name ?? 'Lead',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textMain,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  PhoneFormatter.formatE164(lead?.phoneE164),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primary,
                  ),
                ),
                if (lead?.company != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    lead!.company!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14,
                      color: AppTheme.textMuted,
                    ),
                  ),
                ],
                const SizedBox(height: 24),

                // Timer badge
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppTheme.background,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppTheme.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.timer_outlined,
                            size: 16, color: AppTheme.textMuted),
                        const SizedBox(width: 6),
                        Text(
                          'Elapsed: ${DateFormatter.formatDuration(_secondsElapsed)}',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textMain,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Call recording notice: the customer must be told.
                if (callingVm.callRecordingEnabled == true) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFBEB),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFFDE68A)),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.mic_none_rounded,
                            size: 18, color: Color(0xFFB45309)),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'This call is recorded for quality review. Tell the customer at the start: "This call is recorded for quality and training."',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF92400E),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 14),

                // Corporate In-App Sales Pitch & Objections Cheat-Sheet
                Center(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.psychology_outlined, size: 18),
                    label: const Text('Sales Pitch & Objections Cheat-Sheet'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.primary,
                      side: const BorderSide(color: AppTheme.primary),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                    onPressed: () {
                      PitchCheatSheet.show(
                        context,
                        leadName: callingVm.activeLead?.name ?? '',
                        company: callingVm.activeLead?.company,
                      );
                    },
                  ),
                ),

                const Spacer(),

                // Detecting or Instruction Card
                if (callingVm.isDetectingCallLog) ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppTheme.infoLight,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppTheme.info.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Reading SIM Call Log Proof...',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.textMain,
                                ),
                              ),
                              Text(
                                'Matching outgoing call (${callingVm.detectionSecondsRemaining}s window)',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: AppTheme.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppTheme.infoLight,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppTheme.info.withValues(alpha: 0.3)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline,
                            color: AppTheme.info, size: 20),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Place the call in your SIM phone dialer. Once finished, tap below to verify call log and submit mandatory notes.',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textMain,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Button to proceed to detection and dialog
                  ElevatedButton.icon(
                    onPressed: _startVerificationFlow,
                    icon: const Icon(Icons.verified_outlined, size: 20),
                    label: const Text('Call Finished → Verify Log'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primary,
                      minimumSize: const Size.fromHeight(52),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
