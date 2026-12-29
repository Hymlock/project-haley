import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:xml/xml.dart';
import 'haley_document_workspace.dart';
import 'haley_document_tools.dart';
import 'haley_filing.dart';
import 'haley_library.dart';
import 'haley_name_match.dart';

enum SlideAction { title, bullet, larger }

typedef SlideEdit = ({int? number, String title, SlideAction action});

final class _NoSlideText implements Exception {
  const _NoSlideText();
}

abstract final class HaleySlides {
  static SlideEdit? match(String said) {
    final words = said.trim().replaceFirst(
      RegExp(r'^(?:please |can you |could you )', caseSensitive: false),
      '',
    );
    final bullet = RegExp(
      r'^add (?:a |one )?bullet(?: point)? (?:to|on) slide (\d+) (?:saying|that says|with (?:the )?text) (.+)$',
      caseSensitive: false,
    ).firstMatch(words);
    if (bullet != null)
      return (
        number: int.tryParse(bullet[1]!) ?? -1,
        title: bullet[2]!.trim(),
        action: SlideAction.bullet,
      );
    final size = RegExp(
      r"^(?:make (?:the )?slide (\d+)(?:['’]s|s)? text (?:bigger|larger)|(?:enlarge|increase(?: the size of)?) (?:the )?text (?:on|in) slide (\d+))$",
      caseSensitive: false,
    ).firstMatch(words.replaceFirst(RegExp(r'[.!?]+$'), ''));
    if (size != null)
      return (
        number: int.tryParse(size[1] ?? size[2]!) ?? -1,
        title: '',
        action: SlideAction.larger,
      );
    final m = RegExp(
      r"^(?:add (?:a |one )?(?:new )?slide (?:about|titled|called|on|with (?:the )?title)|(?:change|set|rename|update) (?:the )?(?:slide (\d+)(?:['’]s|s)?(?: title)?|title (?:of|on|for) slide (\d+)) to) (.+)$",
      caseSensitive: false,
    ).firstMatch(words);
    if (m == null) return null;
    return (
      number: m[1] == null && m[2] == null
          ? null
          : int.tryParse(m[1] ?? m[2]!) ?? -1,
      title: m[3]!.trim(),
      action: SlideAction.title,
    );
  }

  // Do not capture the navigator, document workspace or channel in the worker.
  static Future<Uint8List> _editCopy(Uint8List bytes, SlideEdit edit) =>
      Isolate.run(() => revise(bytes, edit));

  static Future<String> save(SlideEdit edit, bool Function() unlocked) async {
    final filing = HaleyFiling.instance, ws = HaleyDocumentWorkspace.instance;
    final session = HaleyDocumentTools.sessionGeneration;
    bool sameSession() =>
        session == HaleyDocumentTools.sessionGeneration &&
        unlocked() &&
        !ws.officeModified &&
        !ws.busy;
    if (!unlocked()) return 'Unlock your phone before editing a presentation.';
    if (edit.number != null && edit.number! < 1)
      return 'Slide numbers start at 1. Nothing was saved.';
    final folder = await filing.channel.invokeMethod<String>('chosenFolder');
    if (folder == null)
      return 'Choose a folder containing your presentation in Files first.';
    if (ws.officeModified || ws.busy)
      return 'Save the document in the editor first.';
    final rows = await filing.channel.invokeListMethod<Object?>('list', {
      'path': folder,
    });
    final decks = {
      for (final row in (rows ?? []).whereType<Map>())
        if (row['directory'] == false &&
            row['name'].toString().toLowerCase().endsWith('.pptx'))
          row['name'] as String: row['path'] as String,
    };
    if (decks.isEmpty)
      return 'I found no PowerPoint presentation in the chosen folder.';
    Future<bool> sameFolder() async {
      if (!sameSession()) return false;
      final selected = await filing.channel.invokeMethod<String>(
        'chosenFolder',
      );
      return sameSession() && selected == folder;
    }

    Future<String> apply(String name) async {
      try {
        if (!await sameFolder())
          return 'The presentation session changed. Nothing was saved.';
        final bytes = await filing.channel.invokeMethod<Uint8List>(
          'readPresentation',
          {'path': decks[name]},
        );
        if (bytes == null) return 'I could not read $name.';
        final revised = await _editCopy(bytes, edit);
        if (!await sameFolder())
          return 'The presentation session changed. Nothing was saved.';
        final saved = await filing.lib.save(
          LibraryKind.documents,
          revised,
          'pptx',
          name: '${name.substring(0, name.length - 5)} edited',
        );
        final outcome = switch (edit.action) {
          SlideAction.title => 'with the title ${edit.title}',
          SlideAction.bullet => 'with the bullet on slide ${edit.number}',
          SlideAction.larger => 'with larger text on slide ${edit.number}',
        };
        return 'I saved ${saved.name} in Files $outcome. The original is unchanged.';
      } on _NoSlideText {
        return 'That slide has no editable text. Nothing was saved.';
      } on RangeError {
        return 'That slide number is outside the presentation.';
      } on Object {
        return 'I could not edit $name. Check folder access and use a standard PowerPoint file up to 12 megabytes.';
      }
    }

    Future<String> pick(String name) async {
      if (edit.action == SlideAction.title) return apply(name);
      if (!await sameFolder())
        return 'The presentation session changed. Nothing was saved.';
      final action = edit.action == SlideAction.bullet
          ? 'add the bullet "${edit.title}" to slide ${edit.number}'
          : 'make the text on slide ${edit.number} larger';
      return HaleyDocumentTools.instance.holdConfirm(
        'I can $action in a copy of $name. Say yes to save the copy. The original will stay unchanged.',
        verbs: const {'save', 'keep'},
        always: null,
        run: () => apply(name),
        stillActive: sameSession,
        cancel: 'Okay, I did not save a copy.',
      );
    }

    final current = ws.source?.name;
    if (current != null && current.toLowerCase().endsWith('.pptx')) {
      if (!decks.containsKey(current))
        return 'Choose the folder containing $current first.';
      return pick(current);
    }
    if (decks.length == 1) return pick(decks.keys.single);
    return HaleyNameMatch.instance.ask(
      'presentation',
      'presentation',
      decks.keys.toList(),
      pick,
      keep: false,
    );
  }

  // Use the presentation's relationship order. Slide filenames need not follow it.
  static Uint8List revise(Uint8List bytes, SlideEdit edit) {
    if (edit.title.length > 500 ||
        (edit.action != SlideAction.larger && edit.title.isEmpty) ||
        (edit.action != SlideAction.title && edit.number == null)) {
      throw const FormatException();
    }
    final zip = ZipDecoder().decodeBytes(bytes);
    if (zip.length > 2500 ||
        zip.files.fold<int>(0, (n, f) => n + f.size) > 48000000) {
      throw const FormatException();
    }
    XmlDocument get(String name) {
      final part = zip.findFile(name)!;
      if (part.size > 3000000) throw const FormatException();
      final text = utf8.decode(part.content);
      if (text.contains('<!DOCTYPE')) throw const FormatException();
      return XmlDocument.parse(text);
    }

    void put(String name, Object doc) =>
        zip.addFile(ArchiveFile.bytes(name, utf8.encode(doc.toString())));
    const pres = 'ppt/presentation.xml',
        links = 'ppt/_rels/presentation.xml.rels',
        types = '[Content_Types].xml';
    const r =
        'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    const p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
    const a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
    const rel = 'http://schemas.openxmlformats.org/package/2006/relationships';
    final doc = get(pres), rels = get(links);
    final list = doc.findAllElements('p:sldIdLst').single;
    final slides = list.findElements('p:sldId').toList();
    final number = edit.number;
    if (number != null) {
      final rid = slides[number - 1].getAttribute('r:id');
      final path = rels.rootElement.childElements
          .singleWhere((e) => e.getAttribute('Id') == rid)
          .getAttribute('Target')!;
      final file = path.startsWith('/') ? path.substring(1) : 'ppt/$path';
      if (!RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(file))
        throw const FormatException();
      final slide = get(file);
      final tree = slide.findAllElements('p:spTree').single;
      if (edit.action == SlideAction.larger) {
        _enlarge(tree);
        put(file, slide);
        return ZipEncoder().encodeBytes(zip);
      }
      if (edit.action == SlideAction.bullet) {
        _addBullet(tree, doc, edit.title);
        put(file, slide);
        return ZipEncoder().encodeBytes(zip);
      }
      final titles = tree
          .findElements('p:sp')
          .where(
            (e) => e
                .findAllElements('p:ph')
                .any(
                  (ph) => const {
                    'title',
                    'ctrTitle',
                  }.contains(ph.getAttribute('type')),
                ),
          );
      if (titles.isEmpty) {
        final id =
            tree
                .findAllElements('p:cNvPr')
                .map((e) => int.parse(e.getAttribute('id')!))
                .fold(1, (x, y) => x > y ? x : y) +
            1;
        tree.children.add(
          XmlDocument.parse(shape(id, edit.title)).rootElement.copy(),
        );
      } else {
        final body = titles.first.findElements('p:txBody').single;
        final runs = body.findAllElements('a:t').toList();
        if (runs.isEmpty) {
          body.children.add(
            XmlDocument.parse(
              '<a:p xmlns:a="$a"><a:r><a:t>${XmlText(edit.title).toXmlString()}</a:t></a:r></a:p>',
            ).rootElement.copy(),
          );
        } else {
          for (final run in runs) {
            run.innerText = identical(run, runs.first) ? edit.title : '';
          }
        }
      }
      put(file, slide);
    } else {
      var n = slides.length + 1;
      while (zip.findFile('ppt/slides/slide$n.xml') != null ||
          rels.rootElement.childElements.any(
            (e) => e.getAttribute('Id') == 'rId$n',
          )) {
        n++;
      }
      final id =
          slides
              .map((e) => int.parse(e.getAttribute('id')!))
              .fold(255, (x, y) => x > y ? x : y) +
          1;
      final target = 'slides/slide$n.xml';
      final layout = zip.files
          .firstWhere(
            (f) => RegExp(
              r'^ppt/slideLayouts/slideLayout\d+\.xml$',
            ).hasMatch(f.name),
          )
          .name
          .substring(4);
      final content = get(types);
      void append(XmlElement parent, String xml) =>
          parent.children.add(XmlDocument.parse(xml).rootElement.copy());
      append(
        content.rootElement,
        '<Override xmlns="http://schemas.openxmlformats.org/package/2006/content-types" PartName="/ppt/$target" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>',
      );
      append(
        list,
        '<p:sldId xmlns:p="$p" xmlns:r="$r" id="$id" r:id="rId$n"/>',
      );
      append(
        rels.rootElement,
        '<Relationship xmlns="$rel" Id="rId$n" Type="$r/slide" Target="$target"/>',
      );
      put(types, content);
      put(pres, doc);
      put(links, rels);
      put(
        'ppt/slides/_rels/slide$n.xml.rels',
        '<Relationships xmlns="$rel"><Relationship Id="rId1" Type="$r/slideLayout" Target="../$layout"/></Relationships>',
      );
      put(
        'ppt/$target',
        '<p:sld xmlns:p="$p" xmlns:a="$a"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>${shape(2, edit.title)}</p:spTree></p:cSld></p:sld>',
      );
    }
    return ZipEncoder().encodeBytes(zip);
  }

  static const _drawing =
      'http://schemas.openxmlformats.org/drawingml/2006/main';
  static const _slide =
      'http://schemas.openxmlformats.org/presentationml/2006/main';

  static void _enlarge(XmlElement tree) {
    var changed = false;
    for (final paragraph in tree.findAllElements('a:p')) {
      final inherited = int.tryParse(
        paragraph
                .getElement('a:pPr')
                ?.getElement('a:defRPr')
                ?.getAttribute('sz') ??
            '',
      );
      final box = paragraph.ancestors
          .whereType<XmlElement>()
          .where((el) => el.name.qualified == 'p:sp')
          .firstOrNull;
      final title =
          box
              ?.findAllElements('p:ph')
              .any(
                (ph) => const {
                  'title',
                  'ctrTitle',
                }.contains(ph.getAttribute('type')),
              ) ??
          false;
      for (final run in paragraph.findElements('a:r')) {
        if (run.getElement('a:t')?.innerText.trim().isNotEmpty != true)
          continue;
        var properties = run.getElement('a:rPr');
        final before =
            int.tryParse(properties?.getAttribute('sz') ?? '') ??
            inherited ??
            (title ? 3600 : 1800);
        final grown = (before * 1.2).round();
        final size = (grown > before + 200 ? grown : before + 200).clamp(
          100,
          40000,
        );
        if (size <= before) continue;
        if (properties == null) {
          properties = XmlElement(XmlName('rPr', 'a'));
          run.children.insert(0, properties);
        }
        properties.setAttribute('sz', '$size');
        changed = true;
      }
    }
    if (!changed) throw const _NoSlideText();
  }

  static void _addBullet(
    XmlElement tree,
    XmlDocument presentation,
    String words,
  ) {
    final paragraph =
        '<a:p xmlns:a="$_drawing"><a:pPr marL="342900" indent="-171450">'
        '<a:buChar char="&#8226;"/></a:pPr><a:r><a:t>${XmlText(words).toXmlString()}</a:t></a:r></a:p>';
    final bodies = [
      for (final shape in tree.findElements('p:sp'))
        if (shape
            .findAllElements('p:ph')
            .any(
              (ph) => const {
                'body',
                'obj',
              }.contains(ph.getAttribute('type') ?? 'obj'),
            ))
          ...shape.findElements('p:txBody'),
    ];
    if (bodies.length == 1) {
      bodies.single.children.add(
        XmlDocument.parse(paragraph).rootElement.copy(),
      );
      return;
    }
    // A title-only slide still needs a bullet. Keep existing objects in place.
    final canvas = presentation.findAllElements('p:sldSz').firstOrNull;
    final width = int.tryParse(canvas?.getAttribute('cx') ?? '') ?? 9144000;
    final height = int.tryParse(canvas?.getAttribute('cy') ?? '') ?? 6858000;
    if (width < 914400 ||
        height < 914400 ||
        width > 51206400 ||
        height > 51206400) {
      throw const FormatException();
    }
    final id =
        1 +
        tree
            .findAllElements('p:cNvPr')
            .map((e) => int.tryParse(e.getAttribute('id') ?? '') ?? 0)
            .fold(1, (left, right) => left > right ? left : right);
    final shape =
        '<p:sp xmlns:p="$_slide" xmlns:a="$_drawing">'
        '<p:nvSpPr><p:cNvPr id="$id" name="Bullet text"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>'
        '<p:spPr><a:xfrm><a:off x="${width ~/ 20}" y="${height * 7 ~/ 10}"/>'
        '<a:ext cx="${width * 9 ~/ 10}" cy="${height ~/ 5}"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>'
        '<p:txBody><a:bodyPr wrap="square"/><a:lstStyle/>$paragraph</p:txBody></p:sp>';
    tree.children.add(XmlDocument.parse(shape).rootElement.copy());
  }

  static String shape(int id, String title) =>
      '<p:sp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><p:nvSpPr><p:cNvPr id="$id" name="Title"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>${XmlText(title).toXmlString()}</a:t></a:r></a:p></p:txBody></p:sp>';
}
