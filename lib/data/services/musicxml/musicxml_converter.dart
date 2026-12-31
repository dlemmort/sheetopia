/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:sheetopia/data/services/musicxml/musicxml_file.dart';
import 'package:sheetopia/data/services/musicxml/verovio_svg_to_pdf.dart';
import 'package:verovio_flutter/verovio_flutter.dart';

class ConvertedMusicXml {
  final Uint8List pdf;
  final String? title;
  final String? composer;
  final String? arranger;

  const ConvertedMusicXml({
    required this.pdf,
    required this.title,
    required this.composer,
    required this.arranger,
  });
}

/// Turns MusicXML into a PDF.
///
/// Everything after the import, including annotations, page cropping and sync,
/// works on the PDF and doesn't need to know about MusicXML.
class MusicXmlConverter {
  const MusicXmlConverter();

  /// verovio_flutter only ships the engraver for these platforms.
  bool get isSupported => Platform.isAndroid || Platform.isIOS;

  /// Throws a [FormatException] if [bytes] are not a MusicXML score.
  Future<ConvertedMusicXml> convert(Uint8List bytes) async {
    final file = await Isolate.run(() => MusicXmlFile.parse(bytes));
    final pages = await engrave(file.engravingXml, _options);
    if (pages.isEmpty) throw const FormatException("The score has no pages");

    final fonts = VerovioPdfFonts(
      music: await rootBundle.load("assets/fonts/Leipzig.ttf"),
      fallback: [
        await rootBundle.load("assets/fonts/Roboto-Regular.ttf"),
        await rootBundle.load("assets/fonts/NotoSansSymbols-Regular.ttf"),
      ],
    );
    return ConvertedMusicXml(
      pdf: await Isolate.run(
        () => verovioSvgToPdf(
          pages,
          format: PdfPageFormat.a4,
          fonts: fonts,
          title: file.title,
          author: file.composer,
          attachedMusicXml: file.xml,
        ),
      ),
      title: file.title,
      composer: file.composer,
      arranger: file.arranger,
    );
  }

  /// A4 in tenths of a millimeter.
  static const _options = {
    "pageWidth": 2100,
    "pageHeight": 2970,
    "pageMarginTop": 100,
    "pageMarginBottom": 100,
    "pageMarginLeft": 100,
    "pageMarginRight": 100,
    "scale": 100,
    "breaks": "auto",
    "footer": "none",
    "smuflTextFont": "none",
  };

  /// Renders [xml] to one SVG per page.
  Future<List<String>> engrave(String xml, Map<String, Object> options) async {
    final resourcePath =
        await VerovioResourceManager.ensureVerovioAssetsReady();
    final verovio = await VerovioAsyncService.spawn(resourcePath: resourcePath);
    try {
      await verovio.setOptionsJson(jsonEncode(options));
      await verovio.loadData(xml);
      return [
        for (var i = 1, n = await verovio.pageCount; i <= n; i++)
          await verovio.renderToSvg(i),
      ];
    } on VerovioException catch (e) {
      throw FormatException("Verovio could not read the score: $e");
    } finally {
      await verovio.dispose();
    }
  }
}
