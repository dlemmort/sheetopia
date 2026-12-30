/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:vector_math/vector_math_64.dart';
import 'package:xml/xml.dart';

/// Fonts for text that the built-in PDF fonts can't show.
class VerovioPdfFonts {
  /// SMuFL music symbols inside text, such as the note in a metronome mark.
  final ByteData music;

  /// Tried in order for everything outside of Latin-1.
  final List<ByteData> fallback;

  const VerovioPdfFonts({required this.music, required this.fallback});
}

/// Draws the SVG pages that Verovio produces into a PDF.
///
/// This only knows the small part of SVG that Verovio uses. General SVG
/// converters don't apply its CSS and get the position of nested text wrong.
Future<Uint8List> verovioSvgToPdf(
  List<String> pages, {
  required PdfPageFormat format,
  required VerovioPdfFonts fonts,
  String? title,
  String? author,
  String? attachedMusicXml,
}) {
  final document = PdfDocument();
  PdfInfo(document, title: title, author: author, creator: "Sheetopia");
  if (attachedMusicXml != null) {
    // keeps the notes available after the conversion
    PdfaAttachedFiles(document, [
      PdfaAttachedFile(
        name: "score.musicxml",
        data: attachedMusicXml,
        subType: "/application/vnd.recordare.musicxml+xml",
        afRelationship: "/Source",
      ),
    ]);
  }
  final fontSet = _FontSet(document, fonts);
  for (final svg in pages) {
    final page = PdfPage(document, pageFormat: format);
    _VerovioPagePainter(page.getGraphics(), fontSet).paint(svg, format);
  }
  return document.save();
}

class _FontSet {
  final PdfDocument _document;
  final VerovioPdfFonts _data;

  _FontSet(this._document, this._data);

  late final PdfFont _regular = PdfFont.times(_document);
  late final PdfFont _bold = PdfFont.timesBold(_document);
  late final PdfFont _italic = PdfFont.timesItalic(_document);
  late final PdfFont _boldItalic = PdfFont.timesBoldItalic(_document);
  late final PdfTtfFont _music = PdfTtfFont(_document, _data.music);
  late final List<PdfTtfFont> _fallback = [
    for (final f in _data.fallback) PdfTtfFont(_document, f),
  ];

  /// The font for [rune], or null if no font has it.
  PdfFont? forRune(int rune, {required bool bold, required bool italic}) {
    if (rune >= 0x20 && rune < 0x7F || rune >= 0xA0 && rune <= 0xFF) {
      if (bold) return italic ? _boldItalic : _bold;
      return italic ? _italic : _regular;
    }
    bool has(PdfTtfFont font) => font.font.charToGlyphIndexMap[rune] != null;
    if (rune >= 0xE000 && rune <= 0xF8FF) return has(_music) ? _music : null;
    return _fallback.where(has).firstOrNull;
  }
}

class _TextRun {
  final PdfFont font;
  final double size;
  final String text;

  _TextRun(this.font, this.size, this.text);

  late final double width = font.stringMetrics(text).advanceWidth * size;
}

class _TextLine {
  final double x;
  final double y;
  final String? anchor;
  final List<_TextRun> runs = [];

  _TextLine(this.x, this.y, this.anchor);
}

class _Style {
  final bool bold;
  final bool italic;
  final double fontSize;

  const _Style({this.bold = false, this.italic = false, this.fontSize = 0});

  static const _boldClasses = {"ending", "fing", "reh", "tempo"};
  static const _italicClasses = {"dir", "dynam", "mNum"};

  /// Applies the attributes of [e] and the rules of Verovio's stylesheet.
  _Style apply(XmlElement e) {
    var bold = this.bold;
    var italic = this.italic;
    if (e.name.local == "g") {
      final classes = e.getAttribute("class")?.split(" ") ?? const [];
      if (classes.any(_boldClasses.contains)) bold = true;
      if (classes.any(_italicClasses.contains)) italic = true;
      if (classes.contains("label")) bold = false;
    }
    final weight = e.getAttribute("font-weight");
    if (weight != null) bold = weight == "bold";
    final style = e.getAttribute("font-style");
    if (style != null) italic = style == "italic" || style == "oblique";
    return _Style(
      bold: bold,
      italic: italic,
      fontSize: _number(e, "font-size") ?? fontSize,
    );
  }
}

double? _number(XmlElement e, String name) {
  final value = e.getAttribute(name);
  if (value == null) return null;
  return double.tryParse(value.replaceFirst(RegExp(r'px$'), ""));
}

List<double> _numbers(String s) =>
    RegExp(r'-?\d*\.?\d+(?:e-?\d+)?')
        .allMatches(s)
        .map((m) => double.parse(m[0]!))
        .toList();

class _VerovioPagePainter {
  final PdfGraphics _canvas;
  final _FontSet _fonts;
  final Map<String, XmlElement> _glyphs = {};

  _VerovioPagePainter(this._canvas, this._fonts);

  void paint(String svg, PdfPageFormat format) {
    final root = XmlDocument.parse(svg).rootElement;
    for (final defs in root.findElements("defs")) {
      for (final glyph in defs.childElements) {
        final id = glyph.getAttribute("id");
        if (id != null) _glyphs[id] = glyph;
      }
    }

    final content = root.getElement("svg");
    final viewBox = content?.getAttribute("viewBox");
    if (content == null || viewBox == null) {
      throw const FormatException("Unexpected Verovio output");
    }
    final [_, _, width, height] = _numbers(viewBox);
    final scale = min(format.width / width, format.height / height);

    _canvas
      ..saveContext()
      // SVG counts from the top, PDF from the bottom
      ..setTransform(
        Matrix4.identity()
          ..translateByDouble(0, format.height, 0, 1)
          ..scaleByDouble(scale, -scale, 1, 1),
      )
      ..setColor(PdfColors.black);
    _paintChildren(content, const _Style());
    _canvas.restoreContext();
  }

  void _paintChildren(XmlElement parent, _Style style) {
    for (final e in parent.childElements) {
      _paint(e, style);
    }
  }

  void _paint(XmlElement e, _Style style) {
    if (e.getAttribute("visibility") == "hidden") return;
    final transform = e.getAttribute("transform");
    if (transform != null) {
      _canvas
        ..saveContext()
        ..setTransform(_parseTransform(transform));
    }
    switch (e.name.local) {
      case "g":
        _paintChildren(e, style.apply(e));
      case "use":
        final href =
            e.getAttribute("href") ??
            e.getAttribute(
              "href",
              namespaceUri: "http://www.w3.org/1999/xlink",
            );
        final glyph = _glyphs[href?.substring(1)];
        if (glyph != null) _paintChildren(glyph, style);
      case "path":
        final d = e.getAttribute("d");
        if (d != null && d.isNotEmpty) {
          _paintShape(e, () => _canvas.drawShape(d));
        }
      case "rect":
        _paintShape(
          e,
          () => _canvas.drawRect(
            _number(e, "x") ?? 0,
            _number(e, "y") ?? 0,
            _number(e, "width") ?? 0,
            _number(e, "height") ?? 0,
          ),
        );
      case "ellipse":
        _paintShape(
          e,
          () => _canvas.drawEllipse(
            _number(e, "cx") ?? 0,
            _number(e, "cy") ?? 0,
            _number(e, "rx") ?? 0,
            _number(e, "ry") ?? 0,
          ),
        );
      case "polygon" || "polyline":
        final p = _numbers(e.getAttribute("points") ?? "");
        if (p.length >= 4) {
          _paintShape(e, () {
            _canvas.moveTo(p[0], p[1]);
            for (var i = 2; i + 1 < p.length; i += 2) {
              _canvas.lineTo(p[i], p[i + 1]);
            }
            if (e.name.local == "polygon") _canvas.closePath();
          });
        }
      case "text":
        _paintText(e, style);
    }
    if (transform != null) _canvas.restoreContext();
  }

  void _paintShape(XmlElement e, void Function() draw) {
    final fill =
        e.getAttribute("fill") != "none" && _number(e, "fill-opacity") != 0;
    final strokeWidth = _number(e, "stroke-width") ?? 0;
    final stroke = strokeWidth > 0 && e.getAttribute("stroke") != "none";
    if (!fill && !stroke) return;

    if (stroke) {
      final dashes = e.getAttribute("stroke-dasharray");
      _canvas
        ..saveContext()
        ..setLineWidth(strokeWidth)
        ..setLineCap(switch (e.getAttribute("stroke-linecap")) {
          "round" => PdfLineCap.round,
          "square" => PdfLineCap.square,
          _ => PdfLineCap.butt,
        })
        ..setLineJoin(switch (e.getAttribute("stroke-linejoin")) {
          "round" => PdfLineJoin.round,
          "bevel" => PdfLineJoin.bevel,
          _ => PdfLineJoin.miter,
        });
      if (dashes != null) _canvas.setLineDashPattern(_numbers(dashes));
    }
    draw();
    if (fill && stroke) {
      _canvas.fillAndStrokePath();
    } else if (fill) {
      _canvas.fillPath();
    } else {
      _canvas.strokePath();
    }
    if (stroke) _canvas.restoreContext();
  }

  void _paintText(XmlElement text, _Style style) {
    final lines = [
      _TextLine(
        _number(text, "x") ?? 0,
        _number(text, "y") ?? 0,
        text.getAttribute("text-anchor"),
      ),
    ];
    _collectRuns(text, style.apply(text), lines);

    for (final line in lines) {
      final width = line.runs.fold(0.0, (sum, r) => sum + r.width);
      var x = switch (line.anchor) {
        "middle" => line.x - width / 2,
        "end" => line.x - width,
        _ => line.x,
      };
      for (final run in line.runs) {
        _canvas
          ..saveContext()
          ..setTransform(
            Matrix4.identity()
              ..translateByDouble(x, line.y, 0, 1)
              ..scaleByDouble(1, -1, 1, 1),
          )
          ..drawString(run.font, run.size, run.text, 0, 0)
          ..restoreContext();
        x += run.width;
      }
    }
  }

  void _collectRuns(XmlElement e, _Style style, List<_TextLine> lines) {
    // whitespace between elements is only indentation
    if (e.childElements.isEmpty) {
      _addRuns(e.innerText, style, lines.last);
      return;
    }
    for (final child in e.childElements) {
      final x = _number(child, "x");
      final y = _number(child, "y");
      if (x != null || y != null) {
        final last = lines.last;
        lines.add(
          _TextLine(
            x ?? last.x,
            y ?? last.y,
            child.getAttribute("text-anchor") ?? last.anchor,
          ),
        );
      }
      _collectRuns(child, style.apply(child), lines);
    }
  }

  void _addRuns(String text, _Style style, _TextLine line) {
    if (style.fontSize <= 0) return;
    PdfFont? font;
    final buffer = StringBuffer();
    void flush() {
      if (buffer.isEmpty) return;
      line.runs.add(_TextRun(font!, style.fontSize, buffer.toString()));
      buffer.clear();
    }

    for (final rune in text.runes) {
      final next = _fonts.forRune(rune, bold: style.bold, italic: style.italic);
      if (next == null) continue;
      if (next != font) flush();
      font = next;
      buffer.writeCharCode(rune);
    }
    flush();
  }

  static final _transformPart = RegExp(r'(\w+)\(([^)]*)\)');

  Matrix4 _parseTransform(String transform) {
    final result = Matrix4.identity();
    for (final part in _transformPart.allMatches(transform)) {
      final v = _numbers(part[2]!);
      switch (part[1]) {
        case "translate":
          result.translateByDouble(v[0], v.elementAtOrNull(1) ?? 0, 0, 1);
        case "scale":
          result.scaleByDouble(v[0], v.elementAtOrNull(1) ?? v[0], 1, 1);
        case "rotate":
          final cx = v.elementAtOrNull(1) ?? 0;
          final cy = v.elementAtOrNull(2) ?? 0;
          result
            ..translateByDouble(cx, cy, 0, 1)
            ..rotateZ(radians(v[0]))
            ..translateByDouble(-cx, -cy, 0, 1);
        case "matrix":
          result.multiply(
            Matrix4(
              v[0],
              v[1],
              0,
              0, //
              v[2],
              v[3],
              0,
              0, //
              0,
              0,
              1,
              0, //
              v[4],
              v[5],
              0,
              1,
            ),
          );
      }
    }
    return result;
  }
}
