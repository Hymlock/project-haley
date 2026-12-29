import 'dart:typed_data';

import 'haley_folder_ops.dart';

/// A Word document Haley writes herself: a minimal valid DOCX (title, paragraphs, bullet
/// lines), built here the way [HaleyFolderOps.blankWorkbook] builds a workbook, so no
/// template ships and no Office bridge is needed. Stored (uncompressed) ZIP entries.
abstract final class HaleyDocx {
  static const mime = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';

  static Uint8List build(String title, String body) {
    final lines = body.replaceAll('\r\n', '\n').split('\n');
    final cleanTitle = _plain(title).trim();
    final paragraphs = StringBuffer();
    if (cleanTitle.isNotEmpty) paragraphs.write(_paragraph(cleanTitle, bold: true, size: 32));
    var first = true;
    for (final raw in lines) {
      var line = raw.trim();
      if (line.isEmpty) continue;
      final heading = line.startsWith('#');
      // A line wholly marked **like this** is a bold line ("make that bold").
      final strong = !heading && RegExp(r'^\*\*.+\*\*$').hasMatch(line);
      line = line.replaceFirst(RegExp(r'^#+\s*'), '');
      // The model often repeats the title as its first line; the document has it once.
      if (first && _plain(line).toLowerCase() == cleanTitle.toLowerCase()) {
        first = false;
        continue;
      }
      first = false;
      final bullet = RegExp(r'^[-*•]\s+').hasMatch(line);
      if (bullet) line = '• ${line.replaceFirst(RegExp(r'^[-*•]\s+'), '')}';
      paragraphs.write(_paragraph(_plain(line), bold: heading || strong, size: heading ? 26 : null));
    }
    const ct = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '</Types>';
    const rels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
        '</Relationships>';
    final core = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:title>${_escape(cleanTitle)}</dc:title><dc:creator>Haley</dc:creator>'
        '</cp:coreProperties>';
    final doc = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:body>$paragraphs<w:sectPr><w:pgSz w:w="12240" w:h="15840"/>'
        '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>'
        '</w:sectPr></w:body></w:document>';
    return HaleyFolderOps.storedZip({
      '[Content_Types].xml': ct,
      '_rels/.rels': rels,
      'docProps/core.xml': core,
      'word/document.xml': doc,
    });
  }

  static String _paragraph(String text, {bool bold = false, int? size}) {
    final props = bold || size != null
        ? '<w:rPr>${bold ? '<w:b/>' : ''}${size != null ? '<w:sz w:val="$size"/>' : ''}</w:rPr>'
        : '';
    return '<w:p><w:r>$props<w:t xml:space="preserve">${_escape(text)}</w:t></w:r></w:p>';
  }

  /// Markdown emphasis off; characters XML 1.0 cannot hold removed.
  static String _plain(String s) => s
      .replaceAll(RegExp(r'\*\*|__'), '')
      .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]'), '');

  static String _escape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}