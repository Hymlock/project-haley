import 'package:flutter/material.dart';

import '../app.dart';
import '../services/wake_image_tool.dart';
import 'haley_picture_viewer.dart';

/// In-activity preview, not a system overlay or an app-launch permission.
class HaleyWakeImagePanel extends StatelessWidget {
  const HaleyWakeImagePanel({super.key, required this.tool});
  final WakeImageTool tool;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<WakeImagePresentation?>(
        valueListenable: tool.presentation,
        builder: (context, presentation, _) {
          if (presentation == null) return const SizedBox.shrink();
          final bytes = presentation.bytes;
          return SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Card(
                  elevation: 8,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          title: Text(
                            bytes == null
                                ? 'Generated images'
                                : 'Generated image',
                          ),
                          subtitle: bytes == null
                              ? null
                              : const Text('Tap to open, hold for save and share'),
                          trailing: IconButton(
                            tooltip: 'Close image preview',
                            onPressed: tool.dismiss,
                            icon: const Icon(Icons.close),
                          ),
                        ),
                        if (bytes != null)
                          SizedBox(
                            height: MediaQuery.sizeOf(context).height * 0.40,
                            // This panel sits above the app's navigator, so the viewer and
                            // menu open through the app navigator, with the panel closed first
                            // so it never covers the full-screen viewer.
                            child: GestureDetector(
                              onTap: () {
                                final nav = PrivateAgentApp.navigatorKey.currentContext;
                                if (nav == null) return;
                                tool.dismiss();
                                HaleyPictureViewer.open(nav, [bytes], 0, made: true);
                              },
                              onLongPress: () {
                                final nav = PrivateAgentApp.navigatorKey.currentContext;
                                if (nav == null) return;
                                tool.dismiss();
                                HaleyPictureActions.menu(nav, [bytes], 0, made: true);
                              },
                              child: Image.memory(
                                bytes,
                                fit: BoxFit.contain,
                                semanticLabel: 'Generated image. Tap to open, hold for options.',
                                errorBuilder: (_, _, _) => const Center(
                                  child: Text('Image preview unavailable'),
                                ),
                              ),
                            ),
                          )
                        else if (presentation.labels.isNotEmpty)
                          SizedBox(
                            height: MediaQuery.sizeOf(context).height * 0.30,
                            child: ListView.builder(
                              itemCount: presentation.labels.length,
                              itemBuilder: (_, index) => ListTile(
                                title: Text(
                                  '${index + 1}. ${presentation.labels[index]}',
                                ),
                              ),
                            ),
                          )
                        else
                          const Padding(
                            padding: EdgeInsets.all(12),
                            child: Text('No generated images yet.'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
}
