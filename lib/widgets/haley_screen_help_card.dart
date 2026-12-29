import 'package:flutter/material.dart';
import '../services/haley_screen_help.dart';
import 'haley_card_host.dart' show HaleyTouchArea;

class HaleyScreenHelpCard extends StatelessWidget {
  const HaleyScreenHelpCard({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: HaleyScreenHelp.card,
    builder: (context, text, _) => text.isEmpty
        ? const SizedBox.shrink()
        : SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: HaleyTouchArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 440,
                    maxHeight: MediaQuery.sizeOf(context).height * .55,
                  ),
                  child: Card(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          title: const Text('What you can say'),
                          trailing: IconButton(
                            tooltip: 'Close',
                            onPressed: HaleyScreenHelp.close,
                            icon: const Icon(Icons.close),
                          ),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              heightFactor: 1,
                              child: Text(text),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
  );
}
