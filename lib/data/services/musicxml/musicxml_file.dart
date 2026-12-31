/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart';

const musicXmlExtensions = ["musicxml", "mxl", "xml"];

bool hasMusicXmlExtension(String fileName) {
  final ext = path.extension(fileName).toLowerCase();
  return ext.isNotEmpty && musicXmlExtensions.contains(ext.substring(1));
}

/// A MusicXML score with the metadata that can be read from its header.
class MusicXmlFile {
  final String xml;

  /// [xml] adjusted so that the engraver doesn't drop anything.
  final String engravingXml;
  final String? title;
  final String? composer;
  final String? arranger;

  const MusicXmlFile._({
    required this.xml,
    required this.engravingXml,
    required this.title,
    required this.composer,
    required this.arranger,
  });

  /// Reads plain (`.musicxml`, `.xml`) and compressed (`.mxl`) MusicXML.
  ///
  /// Throws a [FormatException] if [bytes] are not a MusicXML score.
  factory MusicXmlFile.parse(Uint8List bytes) {
    final isZip = bytes.length > 1 && bytes[0] == 0x50 && bytes[1] == 0x4B;
    final xml = _decode(isZip ? _unzip(bytes) : bytes);

    // XmlException is a FormatException
    final root = XmlDocument.parse(xml).rootElement;
    if (root.name.local != "score-partwise" &&
        root.name.local != "score-timewise") {
      throw FormatException("Not a MusicXML score: <${root.name.local}>");
    }

    String? text(XmlElement? e) {
      final value = e?.innerText.trim().replaceAll(RegExp(r'\s+'), " ");
      return value == null || value.isEmpty ? null : value;
    }

    final creators = root.getElement("identification")?.findElements("creator");
    String? creator(String type) => text(
      creators?.where((c) => c.getAttribute("type") == type).firstOrNull,
    );

    return MusicXmlFile._(
      xml: xml,
      engravingXml: _splitMarkedRests(root) ? root.toXmlString() : xml,
      title:
          text(root.getElement("work")?.getElement("work-title")) ??
          text(root.getElement("movement-title")),
      composer: creator("composer"),
      arranger: creator("arranger"),
    );
  }

  /// Verovio drops tempo, text and rehearsal marks at the start of a
  /// multi-measure rest. Draws the marked measure on its own and lets the rest
  /// begin one measure later.
  ///
  /// Returns whether anything in [root] changed.
  static bool _splitMarkedRests(XmlElement root) {
    if (root.name.local != "score-partwise") return false;
    final parts = [
      for (final part in root.findElements("part"))
        part.findElements("measure").toList(),
    ];
    final marked = <int>{
      for (final measures in parts)
        for (final (i, measure) in measures.indexed)
          if (measure.getElement("direction") != null) i,
    };

    var changed = false;
    for (final measures in parts) {
      // backwards, so that a moved rest isn't looked at again
      for (var i = measures.length - 1; i >= 0; i--) {
        if (!marked.contains(i)) continue;
        for (final rest
            in measures[i].findAllElements("multiple-rest").toList()) {
          final style = rest.parentElement!;
          final left = (int.tryParse(rest.innerText.trim()) ?? 0) - 1;
          style.remove();
          changed = true;
          if (left < 2 || i + 1 >= measures.length) continue;
          rest.innerText = "$left";
          measures[i + 1].children.insert(
            0,
            XmlElement(const XmlName.parts("attributes"), [], [style]),
          );
        }
      }
    }
    return changed;
  }

  static Uint8List _unzip(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } on ArchiveException catch (e) {
      throw FormatException("Damaged MXL file: ${e.message}");
    }

    final container = archive.findFile("META-INF/container.xml");
    final rootPath = container == null
        ? null
        : XmlDocument.parse(_decode(container.readBytes()!))
              .findAllElements("rootfile")
              .firstOrNull
              ?.getAttribute("full-path");
    final score = rootPath != null
        ? archive.findFile(rootPath)
        : archive.files
              .where(
                (f) =>
                    f.isFile &&
                    !f.name.startsWith("META-INF/") &&
                    hasMusicXmlExtension(f.name),
              )
              .firstOrNull;
    final content = score?.readBytes();
    if (content == null) throw const FormatException("No score in MXL file");
    return content;
  }

  static String _decode(Uint8List bytes) {
    if (bytes.length >= 2) {
      final bom = bytes[0] << 8 | bytes[1];
      if (bom == 0xFEFF || bom == 0xFFFE) {
        final data = ByteData.sublistView(bytes);
        final endian = bom == 0xFEFF ? Endian.big : Endian.little;
        return String.fromCharCodes([
          for (var i = 2; i + 1 < bytes.length; i += 2)
            data.getUint16(i, endian),
        ]);
      }
    }
    final start =
        bytes.length >= 3 &&
            bytes[0] == 0xEF &&
            bytes[1] == 0xBB &&
            bytes[2] == 0xBF
        ? 3
        : 0;
    final body = Uint8List.sublistView(bytes, start);
    final declaration = latin1.decode(
      Uint8List.sublistView(body, 0, body.length < 100 ? body.length : 100),
    );
    final isLatin1 = RegExp(
      '^<\\?xml[^>]*encoding=["\']iso-8859-1["\']',
      caseSensitive: false,
    ).hasMatch(declaration);
    return isLatin1 ? latin1.decode(body) : utf8.decode(body);
  }
}
