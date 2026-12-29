import 'package:flutter/material.dart';

import '../../services/haley_photo_search.dart';

/// Permissions switch for photo search: Haley looks through the phone's photos with the offline
/// vision model while it charges, so "find the photo of the red car" works.
class HaleyPhotoSearchTile extends StatefulWidget {
  const HaleyPhotoSearchTile({super.key, this.search});
  final HaleyPhotoSearch? search;

  @override
  State<HaleyPhotoSearchTile> createState() => _HaleyPhotoSearchTileState();
}

class _HaleyPhotoSearchTileState extends State<HaleyPhotoSearchTile> {
  late final HaleyPhotoSearch _search = widget.search ?? HaleyPhotoSearch.instance;
  bool _on = false;
  int _count = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final on = await _search.on(), n = await _search.described();
    if (mounted) {
      setState(() {
        _on = on;
        _count = n;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            title: const Text('Photo search'),
            subtitle: Text(
              'Off: Haley does not build or search photo descriptions. On: while charging with Haley open, she looks at new '
              'photos with the offline vision model and keeps a short description of each on the phone, so you can '
              'say "find the photo of the red car". Needs Photos permission and the offline vision model.'
              '${_count > 0 ? ' $_count descriptions stored.' : ''}',
            ),
            value: _on,
            onChanged: (on) async {
              await _search.setOn(on);
              await _load();
              if (mounted && _on != on) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('I could not change Photo search.')),
                );
              }
            },
          ),
          if (_count > 0)
            TextButton(
              onPressed: () async {
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: const Text('Forget photo descriptions?'),
                    content: const Text('Your photos stay on your phone. If Photo search stays on, '
                        'Haley can describe them again while charging.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
                      FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Forget descriptions')),
                    ],
                  ),
                );
                if (confirmed != true || !mounted) return;
                final done = await _search.forget();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done
                    ? 'Photo descriptions forgotten. Your photos are unchanged.'
                    : 'I could not clear the photo descriptions.')));
                await _load();
              },
              child: const Text('Forget photo descriptions'),
            ),
        ],
      );
}
