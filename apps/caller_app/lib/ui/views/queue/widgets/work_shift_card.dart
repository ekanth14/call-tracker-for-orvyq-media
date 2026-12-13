import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../view_models/calling_view_model.dart';

/// Work-shift card: lets the caller clock in / out and shows the time logged
/// today while on duty. There is no daily quota or target — callers are not
/// measured against a mandatory number of hours.
class WorkShiftCard extends StatefulWidget {
  const WorkShiftCard({super.key});

  @override
  State<WorkShiftCard> createState() => _WorkShiftCardState();
}

class _WorkShiftCardState extends State<WorkShiftCard> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final callingVm = context.read<CallingViewModel>();
      callingVm.fetchWorkStatus();
    });
  }

  Future<void> _toggleClockIn(CallingViewModel callingVm) async {
    if (callingVm.isClockedIn) {
      final success = await callingVm.clockOut();
      if (!success && mounted && callingVm.errorMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(callingVm.errorMessage!),
            backgroundColor: AppTheme.danger,
          ),
        );
      }
    } else {
      final success = await callingVm.clockIn();
      if (!success && mounted && callingVm.errorMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(callingVm.errorMessage!),
            backgroundColor: AppTheme.danger,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final callingVm = context.watch<CallingViewModel>();

    if (callingVm.isWorkStatusLoading && callingVm.activeWorkSeconds == 0) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.border),
        ),
        child: const Center(
          child: SizedBox(
            height: 20,
            width: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    final isClockedIn = callingVm.isClockedIn;
    final totalActive = callingVm.activeWorkSeconds;
    final hours = totalActive ~/ 3600;
    final mins = (totalActive % 3600) ~/ 60;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: isClockedIn
                          ? Colors.amber.shade100
                          : Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.timer_outlined,
                      size: 18,
                      color: isClockedIn
                          ? Colors.amber.shade800
                          : Colors.grey.shade600,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Work Shift',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textMain,
                        ),
                      ),
                      Text(
                        isClockedIn
                            ? 'Shift Active • Live Ticking'
                            : 'Clock in to start your shift',
                        style: TextStyle(
                          fontSize: 11,
                          color: isClockedIn
                              ? Colors.amber.shade900
                              : AppTheme.textMuted,
                          fontWeight:
                              isClockedIn ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                    ],
                  ),
                ],
              ),

              // Clock-In / Out Button
              InkWell(
                onTap: () => _toggleClockIn(callingVm),
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: isClockedIn
                        ? Colors.red.shade50
                        : AppTheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isClockedIn
                          ? Colors.red.shade200
                          : AppTheme.primary.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isClockedIn ? Colors.red : AppTheme.primary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isClockedIn ? 'Clock Out' : 'Clock In',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color:
                              isClockedIn ? Colors.red.shade700 : AppTheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 14),

          // Time logged today (no target / quota)
          Row(
            children: [
              Text(
                '${hours}h ${mins}m',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.textMain,
                ),
              ),
              const SizedBox(width: 8),
              const Padding(
                padding: EdgeInsets.only(bottom: 2),
                child: Text(
                  'logged today',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppTheme.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
