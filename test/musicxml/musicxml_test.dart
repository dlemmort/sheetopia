/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/musicxml/musicxml_converter.dart';
import 'package:sheetopia/data/services/musicxml/musicxml_file.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';

const _fixtures = "test/musicxml/fixtures";

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final String root;

  _FakePathProvider(this.root);

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

class _FakePdfValidationService extends PdfValidationService {
  @override
  Future<PdfValidity> validate(String path) async => PdfValidity.valid;
}

/// The native engraver doesn't run on the test host, so this returns what it
/// made of etude.musicxml.
class _FixtureConverter extends MusicXmlConverter {
  @override
  bool get isSupported => true;

  @override
  Future<List<String>> engrave(String xml, Map<String, Object> options) async =>
      [File("$_fixtures/etude.svg").readAsStringSync()];
}

Uint8List _mxl(Map<String, String> files) {
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    archive.addFile(ArchiveFile.bytes(key, utf8.encode(value)));
  }
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  Log.init(LogRepository());
  Log.level = Level.off;

  final etude = File("$_fixtures/etude.musicxml");

  group("parse", () {
    test("reads the metadata", () {
      final file = MusicXmlFile.parse(etude.readAsBytesSync());
      expect(file.title, "Test Étude");
      expect(file.composer, "Antonín Dvořák");
      expect(file.arranger, "A. Arranger");
    });

    test("reads the score named by the container of an mxl", () {
      final file = MusicXmlFile.parse(
        _mxl({
          "META-INF/container.xml":
              '<container><rootfiles><rootfile full-path="a/score.xml"/>'
              '</rootfiles></container>',
          "other.xml": "<score-partwise/>",
          "a/score.xml": etude.readAsStringSync(),
        }),
      );
      expect(file.title, "Test Étude");
    });

    test("reads UTF-16", () {
      final units =
          '<score-partwise><movement-title>é♭</movement-title>'
                  '</score-partwise>'
              .codeUnits;
      final bytes = Uint8List.fromList([
        0xFF, 0xFE, //
        for (final u in units) ...[u & 0xFF, u >> 8],
      ]);
      expect(MusicXmlFile.parse(bytes).title, "é♭");
    });

    test("splits multi-measure rests that start with a marking", () {
      String measure(int n, String content) =>
          '<measure number="$n">$content<note><rest measure="yes"/>'
          '<duration>4</duration></note></measure>';
      String rest(int n) =>
          '<attributes><measure-style><multiple-rest>$n</multiple-rest>'
          '</measure-style></attributes>';
      const mark =
          '<direction><direction-type><words>slow</words></direction-type>'
          '</direction>';
      String score(String part) =>
          '<score-partwise><part id="P1">$part</part></score-partwise>';

      final marked = score(
        measure(1, rest(3) + mark) + measure(2, "") + measure(3, ""),
      );
      final file = MusicXmlFile.parse(utf8.encode(marked));
      expect(file.xml, marked);
      expect(
        file.engravingXml.replaceAll("<attributes/>", ""),
        score(measure(1, mark) + measure(2, rest(2)) + measure(3, "")),
      );

      final short = score(measure(1, rest(2) + mark) + measure(2, ""));
      expect(
        MusicXmlFile.parse(utf8.encode(short)).engravingXml,
        isNot(contains("multiple-rest")),
      );

      final plain = score(measure(1, rest(2)) + measure(2, ""));
      expect(MusicXmlFile.parse(utf8.encode(plain)).engravingXml, plain);
    });

    test("rejects everything else", () {
      for (final bytes in [
        utf8.encode("<html/>"),
        utf8.encode("no xml"),
        utf8.encode(""),
        _mxl({"readme.txt": "hi"}),
        Uint8List.fromList([0x50, 0x4B, 1, 2, 3]),
      ]) {
        expect(() => MusicXmlFile.parse(bytes), throwsFormatException);
      }
    });
  });

  test("converts to a PDF", () async {
    final result = await _FixtureConverter().convert(etude.readAsBytesSync());
    expect(ascii.decode(result.pdf.sublist(0, 5)), "%PDF-");
    final out = Platform.environment["MUSICXML_PDF_OUT"];
    if (out != null) File(out).writeAsBytesSync(result.pdf);
  });

  group("import", () {
    late Directory tempDir;
    late Database db;

    ScoresRepository repo(MusicXmlConverter converter) => ScoresRepository(
      db: db,
      thumbnailService: ThumbnailService(),
      pdfValidationService: _FakePdfValidationService(),
      musicXmlConverter: converter,
    );

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp("musicxml_test");
      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      db = Database(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
      await tempDir.delete(recursive: true);
    });

    test("stores a PDF with the metadata of the score", () async {
      final scores = await repo(_FixtureConverter())
          .importAll([XFile(etude.path)], status: ScoreStatus.needsFirstEdit);

      final score = (await repo(_FixtureConverter())
          .getScore(scores.single.id))!;
      expect(score.title, "Test Étude");
      expect(score.composer, "Antonín Dvořák");
      expect(score.arranger, "A. Arranger");
      expect(score.fileType, FileType.pdf);
      expect(
        ascii.decode((await score.file!.readAsBytes()).sublist(0, 5)),
        "%PDF-",
      );
    });

    test("rejects xml that is not a score", () async {
      final file = File("${tempDir.path}/page.xml");
      await file.writeAsString("<html/>");
      await expectLater(
        repo(_FixtureConverter())
            .importAll([XFile(file.path)], status: ScoreStatus.needsFirstEdit),
        throwsA(isA<InvalidMusicXmlException>()),
      );
      expect(await db.managers.scoresTable.get(), isEmpty);
    });

    test("is not offered without the native engraver", () async {
      final desktop = repo(const MusicXmlConverter());
      expect(desktop.scoreFileTypeGroup.single.label, "PDF");
      await expectLater(
        desktop.importAll([
          XFile(etude.path),
        ], status: ScoreStatus.needsFirstEdit),
        throwsA(isA<InvalidFileTypeException>()),
      );
    });
  });
}
