import 'package:flutter/material.dart';

import '../../services/haley_otp.dart';

/// Permissions switch for 2FA auto-type, with the automatic option under it.
class HaleyOtpTile extends StatefulWidget {
  const HaleyOtpTile({super.key, this.otp});
  final HaleyOtp? otp;

  @override
  State<HaleyOtpTile> createState() => _HaleyOtpTileState();
}

class _HaleyOtpTileState extends State<HaleyOtpTile> {
  late final HaleyOtp _otp = widget.otp ?? HaleyOtp.instance;
  OtpStatus _s = const OtpStatus();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await _otp.status();
    if (mounted) setState(() => _s = s);
  }

  @override
  Widget build(BuildContext context) {
    final missing = [
      if (!_s.reader) 'the message reader',
      if (!_s.screenControl) 'Haley Screen Control',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          title: const Text('2FA auto-type'),
          subtitle: Text(
            'Off: Haley ignores sign-in codes. On: when a code arrives by text or email, say "type the code" '
            'and Haley types it into the box you tapped. The code stays on the phone for three minutes and is never '
            'spoken, saved or sent.${_s.on && missing.isNotEmpty ? ' Also needs ${missing.join(' and ')}.' : ''}',
          ),
          value: _s.on,
          onChanged: (on) async {
            await _otp.setOn(on);
            await _load();
          },
        ),
        if (_s.on)
          SwitchListTile(
            title: const Text('Type codes automatically'),
            subtitle: const Text('Fill a code box that is already selected as soon as the code arrives, without asking.'),
            value: _s.auto,
            onChanged: (on) async {
              await _otp.setAuto(on);
              await _load();
            },
          ),
      ],
    );
  }
}
