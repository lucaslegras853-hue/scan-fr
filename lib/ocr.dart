import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';

/// Une zone de texte trouvée sur une planche (coordonnées en pixels de l'image).
class Bubble {
  final double x, y, w, h;
  final String en;
  String fr = '';
  Bubble(this.x, this.y, this.w, this.h, this.en);

  Map<String, dynamic> toJson() =>
      {'x': x, 'y': y, 'w': w, 'h': h, 'en': en, 'fr': fr};
}

class PageScan {
  final int width, height;
  final List<Bubble> bubbles;
  PageScan(this.width, this.height, this.bubbles);
}

/// Lit le texte des planches avec la reconnaissance de texte de Google (hors ligne).
/// Les images très hautes (webtoons) sont découpées en morceaux, sinon le texte
/// devient trop petit pour être lu.
class MangaOcr {
  final TextRecognizer _latin = TextRecognizer(script: TextRecognitionScript.latin);
  TextRecognizer? _japanese;

  TextRecognizer _recFor(String lang) => lang == 'ja'
      ? (_japanese ??= TextRecognizer(script: TextRecognitionScript.japanese))
      : _latin;
  int _n = 0;

  Future<PageScan> scan(Uint8List bytes, {String lang = 'en'}) async {
    final rec = _recFor(lang);
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    codec.dispose();
    final img = frame.image;
    final w = img.width, h = img.height;
    try {
      if (w < 300 || h < 300) return PageScan(w, h, []);

      final int tileH = (w * 1.6).round().clamp(600, 4000).toInt();
      final overlap = (tileH * 0.2).round();
      final step = tileH - overlap;
      final dir = await getTemporaryDirectory();
      final bubbles = <Bubble>[];

      for (var top = 0; top < h; top += step) {
        final bottom = (top + tileH) > h ? h : top + tileH;
        final first = top == 0;
        final last = bottom >= h;
        // Les petites images sont agrandies avant la lecture : le texte gras ou
        // serré des scans est bien mieux reconnu.
        final double sc = w < 1100 ? 2.0 : 1.0;
        final png = await _crop(img, top, bottom - top, sc);
        final f = File('${dir.path}/scanfr_${_n++}.png');
        await f.writeAsBytes(png, flush: true);
        try {
          final res = await rec.processImage(InputImage.fromFilePath(f.path));
          // Dans la zone qui se chevauche, on ne garde chaque bulle qu'une fois.
          final keepFrom = first ? double.negativeInfinity : top + overlap / 2;
          final keepTo = last ? double.infinity : bottom - overlap / 2;
          for (final b in res.blocks) {
            final r0 = b.boundingBox;
            final r = ui.Rect.fromLTRB(r0.left / sc, r0.top / sc, r0.right / sc, r0.bottom / sc);
            final cy = top + r.center.dy;
            if (cy < keepFrom || cy >= keepTo) continue;
            final lines = b.lines.map((l) => l.text).toList();
            final text = lang == 'ja' ? cleanJapanese(lines) : cleanText(lines);
            if (text == null) continue;
            final lineH = b.lines.isEmpty ? r.height : r.height / b.lines.length;
            final double pad = (lineH * 0.35).clamp(3.0, 30.0).toDouble();
            final double x0 = (r.left - pad).clamp(0.0, w.toDouble()).toDouble();
            final double x1 = (r.right + pad).clamp(0.0, w.toDouble()).toDouble();
            final double y0 = (top + r.top - pad).clamp(0.0, h.toDouble()).toDouble();
            final double y1 = (top + r.bottom + pad).clamp(0.0, h.toDouble()).toDouble();
            var bx = x0, bw = x1 - x0;
            final bh = y1 - y0;
            if (lang == 'ja' && bh > bw * 1.4) {
              // Bulle verticale : on l'élargit pour que le français tienne.
              final nw = (bh * 0.65).clamp(bw, w.toDouble());
              bx = (bx - (nw - bw) / 2).clamp(0.0, w - nw).toDouble();
              bw = nw.toDouble();
            }
            bubbles.add(Bubble(bx, y0, bw, bh, text));
          }
        } finally {
          if (await f.exists()) await f.delete();
        }
        if (last) break;
      }
      final merged = lang == 'ja' ? bubbles : mergeFragments(bubbles);
      // Planche de manga : lecture de droite à gauche. Webtoon (image très
      // haute) : de gauche à droite.
      return PageScan(w, h, readingOrder(merged, rtl: h < w * 2.5));
    } finally {
      img.dispose();
    }
  }

  Future<Uint8List> _crop(ui.Image img, int top, int height, double sc) async {
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    final wd = img.width.toDouble();
    canvas.drawImageRect(
      img,
      ui.Rect.fromLTWH(0, top.toDouble(), wd, height.toDouble()),
      ui.Rect.fromLTWH(0, 0, wd * sc, height * sc),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    final pic = rec.endRecording();
    final out = await pic.toImage((img.width * sc).round(), (height * sc).round());
    pic.dispose();
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    out.dispose();
    return data!.buffer.asUint8List();
  }

  /// La lecture du texte coupe parfois une bulle en plusieurs morceaux :
  /// traduits séparément, ils donnent des phrases sans queue ni tête.
  /// On recolle les morceaux qui se touchent et sont alignés l'un sous l'autre.
  static List<Bubble> mergeFragments(List<Bubble> list) {
    final bs = List<Bubble>.from(list);
    var changed = true;
    while (changed) {
      changed = false;
      for (var i = 0; i < bs.length && !changed; i++) {
        for (var j = i + 1; j < bs.length; j++) {
          final p = bs[i], q = bs[j];
          if (!_sameBubble(p, q)) continue;
          final a = p.y <= q.y ? p : q;
          final b = identical(a, p) ? q : p;
          final x0 = a.x < b.x ? a.x : b.x;
          final y0 = a.y < b.y ? a.y : b.y;
          final x1 = (a.x + a.w) > (b.x + b.w) ? a.x + a.w : b.x + b.w;
          final y1 = (a.y + a.h) > (b.y + b.h) ? a.y + a.h : b.y + b.h;
          bs[i] = Bubble(x0, y0, x1 - x0, y1 - y0, _joinText(a.en, b.en));
          bs.removeAt(j);
          changed = true;
          break;
        }
      }
    }
    return bs;
  }

  static bool _sameBubble(Bubble a, Bubble b) {
    final left = a.x > b.x ? a.x : b.x;
    final right = (a.x + a.w) < (b.x + b.w) ? a.x + a.w : b.x + b.w;
    final narrow = a.w < b.w ? a.w : b.w;
    if (right - left < narrow * 0.5) return false; // pas l'un sous l'autre
    final top = a.y > b.y ? a.y : b.y;
    final bottom = (a.y + a.h) < (b.y + b.h) ? a.y + a.h : b.y + b.h;
    return top - bottom <= 0; // les zones (avec leur marge) se touchent
  }

  static final _endsSentence = RegExp(r'[.!?…:"»)\]]$');

  static String _joinText(String a, String b) {
    if (a.endsWith('-')) return a.substring(0, a.length - 1) + b;
    if (!_endsSentence.hasMatch(a) &&
        b.length > 1 &&
        RegExp(r'^[A-Z][a-z]').hasMatch(b) &&
        !b.startsWith('I ') &&
        !b.startsWith("I'")) {
      // Milieu de phrase : la majuscule ajoutée au nettoyage n'a pas lieu d'être.
      b = b[0].toLowerCase() + b.substring(1);
    }
    return '$a $b';
  }

  /// Range les bulles dans l'ordre où on les lit, pour que la traduction
  /// suive la conversation.
  static List<Bubble> readingOrder(List<Bubble> list, {required bool rtl}) {
    final sorted = List<Bubble>.from(list)..sort((a, b) => a.y.compareTo(b.y));
    final rows = <List<Bubble>>[];
    for (final b in sorted) {
      if (rows.isNotEmpty) {
        final first = rows.last.first;
        final overlap = ((first.y + first.h) < (b.y + b.h) ? first.y + first.h : b.y + b.h) - b.y;
        final small = first.h < b.h ? first.h : b.h;
        if (overlap >= small * 0.3) {
          rows.last.add(b);
          continue;
        }
      }
      rows.add([b]);
    }
    final out = <Bubble>[];
    for (final r in rows) {
      r.sort((a, b) => rtl ? b.x.compareTo(a.x) : a.x.compareTo(b.x));
      out.addAll(r);
    }
    return out;
  }

  static final _jp = RegExp(r'[\u3040-\u30ff\u4e00-\u9fff\uff66-\uff9f]');

  /// Japonais : pas d'espaces entre les lignes, et on ne garde que les blocs
  /// qui contiennent vraiment du japonais.
  static String? cleanJapanese(List<String> lines) {
    final s = lines.map((l) => l.trim()).where((l) => l.isNotEmpty).join('');
    if (_jp.allMatches(s).length < 1) return null;
    if (_watermark.hasMatch(s)) return null;
    return s;
  }

  static final _watermark = RegExp(r'(www\.|https?://|\.com\b|\.net\b|\.org\b|discord\.gg)',
      caseSensitive: false);
  static final _letter = RegExp(r'[A-Za-z]');
  static final _upper = RegExp(r'[A-Z]');

  static final _token = RegExp(r"[A-Za-z0-9$|€£]+(?:['’][A-Za-z0-9$|]+)*");
  static final _hasLetter = RegExp(r'[A-Za-z]');
  static final _numberWord =
      RegExp(r'^\d+(st|nd|rd|th|k|am|pm)?$', caseSensitive: false);

  /// Erreurs de lecture classiques sur les lettres en majuscules des scans :
  /// $ ou 5 lus à la place de S, 0 à la place de O, 1 ou | à la place de I.
  /// On ne corrige qu'à l'intérieur des mots (les vrais nombres restent).
  static String fixOcr(String s) {
    s = s.replaceAll('š', 's').replaceAll('Š', 'S');
    return s.replaceAllMapped(_token, (m) {
      final t = m[0]!;
      if (!_hasLetter.hasMatch(t) && t != r'$') return t;
      if (_numberWord.hasMatch(t)) return t;
      return t
          .replaceAll(r'$', 'S')
          .replaceAll('5', 'S')
          .replaceAll('0', 'O')
          .replaceAll('1', 'I')
          .replaceAll('|', 'I');
    });
  }

  /// Recolle les lignes d'une bulle, enlève les déchets et remet en minuscules
  /// le texte écrit EN MAJUSCULES (la traduction marche bien mieux comme ça).
  static String? cleanText(List<String> lines) {
    var s = '';
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (s.endsWith('-') && line.isNotEmpty && _letter.hasMatch(line[0])) {
        s = s.substring(0, s.length - 1) + line;
      } else {
        s = s.isEmpty ? line : '$s $line';
      }
    }
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = fixOcr(s);
    final letters = _letter.allMatches(s).length;
    if (letters < 2) return null;
    if (letters / s.replaceAll(' ', '').length < 0.5) return null;
    if (_watermark.hasMatch(s)) return null;

    final uppers = _upper.allMatches(s).length;
    if (uppers / letters > 0.7) {
      s = s.toLowerCase();
      s = s.replaceAllMapped(RegExp(r"(^|[.!?…]\s+|^[^a-z]*)([a-z])"),
          (m) => '${m[1]}${m[2]!.toUpperCase()}');
      s = s.replaceAllMapped(RegExp(r"\bi\b"), (_) => 'I');
    }
    return s;
  }
}
