import '../theme/app_theme.dart';
import '../theme/haley_look.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/network_audit_service.dart';
import 'haley_loading.dart';

/// The Wi-Fi network check: devices and open ports on the owner's own Wi-Fi.
class NetworkAuditDialog extends StatelessWidget {
  const NetworkAuditDialog({super.key});

  @override
  Widget build(BuildContext context) => const HaleyDark(child: _NetworkAuditDialog());
}

class _NetworkAuditDialog extends StatefulWidget {
  const _NetworkAuditDialog();

  @override
  State<_NetworkAuditDialog> createState() => _NetworkAuditDialogState();
}

class _NetworkAuditDialogState extends State<_NetworkAuditDialog> {
  final NetworkAuditService _service = NetworkAuditService.instance;

  @override
  void initState() {
    super.initState();
    _service.auditNetwork();
  }

  @override
  Widget build(BuildContext context) {
    final cyan = haleyAccent;
    final scheme = Theme.of(context).colorScheme;

    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Container(
          height: 580,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(HaleyDesign.radius),
            border: Border.all(color: cyan.withValues(alpha: 0.40), width: 1.4),
            boxShadow: [
              BoxShadow(
                color: cyan.withValues(alpha: 0.20),
                blurRadius: 32,
              ),
            ],
          ),
          child: ListenableBuilder(
            listenable: _service,
            builder: (context, _) {
              final isAuditing = _service.isAuditing;
              final report = _service.lastReport;

              return Column(
                children: [
                  // Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: cyan.withValues(alpha: 0.15),
                          border: Border.all(color: cyan.withValues(alpha: 0.5)),
                        ),
                        child: Icon(Icons.shield_outlined, color: cyan, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Wi-Fi network check',
                              style: TextStyle(
                                color: cyan,
                                fontSize: HaleyDesign.label,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              'Devices and open ports on your Wi-Fi',
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: Icon(Icons.close, color: scheme.onSurfaceVariant, size: 20),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),

                  const SizedBox(height: 16),

                  // Everything between the title and the button scrolls as one list, so large
                  // text never squeezes the devices out.
                  Expanded(child: ListView(children: [
                  // Security Score Card
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(HaleyDesign.radius),
                      border: Border.all(color: cyan.withValues(alpha: 0.25)),
                    ),
                    // Side by side while both fit; one under the other at large text sizes.
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              report != null ? 'Limited' : (_service.isAuditing ? 'Checking' : 'Unavailable'),
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: HaleyDesign.headline,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            Text(
                              'Local check',
                              style: TextStyle(
                                color: cyan,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ],
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              report?.pingLatencyMs != null ? '${report!.pingLatencyMs} ms' : '--',
                              style: const TextStyle(
                                color: AppTheme.success,
                                fontSize: HaleyDesign.label,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              report != null ? report.subnetPrefix : 'Subnet',
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: HaleyDesign.small,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 12),

                  // Vulnerabilities & Alerts
                  if (report != null && report.vulnerabilities.isNotEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.scrim.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(HaleyDesign.radius),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: report.vulnerabilities.map((v) {
                          final isWarn = v.contains('Unencrypted') || v.contains('active on');
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              children: [
                                Icon(
                                  isWarn ? Icons.warning_amber : Icons.check_circle_outline,
                                  color: isWarn ? AppTheme.warning : AppTheme.success,
                                  size: 13,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    v,
                                    style: TextStyle(
                                      color: isWarn ? AppTheme.warning : scheme.onSurfaceVariant,
                                      fontSize: HaleyDesign.small,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ),

                  const SizedBox(height: 10),

                  // Connected Devices List
                  if (report == null && isAuditing) const HaleyLoading('Checking your network'),
                  for (final dev in report?.devices ?? const <NetworkDevice>[])
                              Container(
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: scheme.onSurface.withValues(alpha: 0.04),
                                  borderRadius: BorderRadius.circular(HaleyDesign.radius),
                                  border: Border.all(
                                    color: dev.isCameraStream
                                        ? AppTheme.warning.withValues(alpha: 0.5)
                                        : cyan.withValues(alpha: 0.2),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      dev.isCameraStream
                                          ? Icons.videocam
                                          : (dev.isGateway ? Icons.router : Icons.devices),
                                      color: dev.isCameraStream ? AppTheme.warning : cyan,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            dev.hostname,
                                            style: TextStyle(
                                              color: scheme.onSurface,
                                              fontSize: HaleyDesign.small,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          Text(
                                            '${dev.ip} • ${dev.vendor}',
                                            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: HaleyDesign.small),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (dev.openPorts.isNotEmpty)
                                      Flexible(child: Wrap(
                                        spacing: 4,
                                        runSpacing: 4,
                                        alignment: WrapAlignment.end,
                                        children: dev.openPorts.map((p) {
                                          return Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: p == 554
                                                  ? AppTheme.warning.withValues(alpha: 0.25)
                                                  : cyan.withValues(alpha: 0.15),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              ':$p',
                                              style: TextStyle(
                                                color: p == 554 ? AppTheme.warning : cyan,
                                                fontSize: HaleyDesign.small,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                      )),
                                  ],
                                ),
                              ),
                  ])),

                  const SizedBox(height: 10),

                  // Rescan Button
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(64, HaleyDesign.touch),
                        backgroundColor: cyan.withValues(alpha: 0.20),
                        foregroundColor: scheme.onSurface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(HaleyDesign.radius),
                          side: BorderSide(color: cyan, width: 1.2),
                        ),
                      ),
                      onPressed: isAuditing
                          ? null
                          : () {
                              HapticFeedback.mediumImpact();
                              _service.auditNetwork();
                            },
                      icon: const Icon(Icons.security, size: 18),
                      label: Text(
                        isAuditing ? 'Checking your network' : 'Check my network',
                        style: const TextStyle(
                          fontSize: HaleyDesign.small,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

