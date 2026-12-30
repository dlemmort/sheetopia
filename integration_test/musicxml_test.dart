/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sheetopia/data/services/musicxml/musicxml_converter.dart';

const _musicXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <work><work-title>Device test</work-title></work>
  <part-list><score-part id="P1"><part-name>Oboe</part-name></score-part></part-list>
  <part id="P1"><measure number="1">
    <attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time>
      <clef><sign>G</sign><line>2</line></clef></attributes>
    <note><pitch><step>A</step><octave>4</octave></pitch><duration>4</duration><type>whole</type></note>
  </measure></part>
</score-partwise>''';

/// Runs the real engraver, which is only available on Android and iOS.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test("engraves MusicXML on the device", () async {
    await pdfrxFlutterInitialize();
    const converter = MusicXmlConverter();
    expect(converter.isSupported, isTrue);

    final result = await converter.convert(utf8.encode(_musicXml));
    expect(result.title, "Device test");

    final pdf = await PdfDocument.openData(result.pdf);
    expect(pdf.pages, hasLength(1));
    expect((await pdf.pages.first.loadText())?.fullText, contains("Oboe"));
    await pdf.dispose();
  });
}
