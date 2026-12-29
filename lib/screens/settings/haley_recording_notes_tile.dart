import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/haley_recording_notes.dart';

/// Switch for recording notes ("turn the recording into notes").
class HaleyRecordingNotesTile extends StatefulWidget {
  const HaleyRecordingNotesTile({super.key});

  @override
  State<HaleyRecordingNotesTile> createState() => _HaleyRecordingNotesTileState();
}

class _HaleyRecordingNotesTileState extends State<HaleyRecordingNotesTile> {
  bool _on = HaleyRecordingNotes.defaultOn;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _on = p.getBool(HaleyRecordingNotes.keyOn) ?? HaleyRecordingNotes.defaultOn);
    });
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        title: const Text('Recording notes'),
        subtitle: const Text(
          'Transcribe Studio recordings on the phone and keep the summary, stated decisions and to-dos '
          'beside the recording. Nothing is sent online.',
        ),
        value: _on,
        onChanged: (v) async {
          await (await SharedPreferences.getInstance()).setBool(HaleyRecordingNotes.keyOn, v);
          if (mounted) setState(() => _on = v);
        },
      );
}
