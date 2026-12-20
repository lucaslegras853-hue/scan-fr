import 'dart:convert';

import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Résultat de la traduction d'une page.
class PageTranslation {
  final List<String> texts;

  /// 'DeepL' ou 'hors ligne' (affiché sur la planche).
  final String engine;
  PageTranslation(this.texts, this.engine);
}

/// Traduit de l'anglais ou du japonais vers le français.
/// - Avec une clé DeepL (gratuite) : bien meilleure qualité, besoin d'internet.
///   Toute la page est envoyée d'un coup, avec le texte des bulles autour et
///   celui de la page d'avant comme contexte : les phrases coupées entre deux
///   bulles et les pronoms sont traduits de façon cohérente.
/// - Sinon : traduction Google intégrée au téléphone, hors ligne (plus approximative).
class Translator {
  String deeplKey = '';

  /// Langue des scans : 'en' (anglais) ou 'ja' (japonais).
  String source = 'en';

  /// Noms à ne jamais traduire. Format : "Rita, Doug" ou, pour changer
  /// l'écriture, "リタ=Rita".
  List<(String, String)> keepNames = [];

  final Map<String, OnDeviceTranslator> _onDevice = {};
  final Map<String, Future<void>> _modelReady = {};
  final Map<String, String> _cache = {};

  // ---------- Mémoire de la série (gardée sur le téléphone) ----------
  // Pour chaque série : les dernières bulles lues (envoyées comme contexte,
  // même au chapitre suivant) et les noms appris tout seuls.

  String _series = '';
  String get series => _series;
  Future<void> _loading = Future.value();

  /// Dernières bulles lues dans cette série.
  List<String> _recent = [];

  /// Noms repérés : combien de pages différentes les contiennent.
  Map<String, int> _seen = {};

  /// Noms appris automatiquement (apparus sur au moins 3 pages).
  List<String> autoNames = [];

  static const _keepRecent = 15;
  static const _learnAfter = 3;

  /// Devine la série à partir de l'adresse : on enlève la partie "chapitre".
  /// ex. site.com/manga/kindergarten-wars/chapter-12 -> site.com/manga/kindergarten-wars
  static String seriesKey(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return '';
    final stop = RegExp(
        r'^(chapitre|chapter|chap|ch|episode|ep|viewer|read|vol|volume|tome)(\b|[-_ ]?\d)|^\d+$');
    final segs = <String>[];
    for (final raw in u.pathSegments) {
      final l = raw.toLowerCase();
      if (l.isEmpty) continue;
      if (stop.hasMatch(l)) break;
      segs.add(l);
      if (segs.length >= 3) break;
    }
    if (segs.isNotEmpty) {
      segs[segs.length - 1] = segs.last.replaceAll(
          RegExp(r'[-_ ]?(chapitre|chapter|chap|ch|episode|ep)[-_ ]?\d.*$'), '');
    }
    final host = u.host.startsWith('www.') ? u.host.substring(4) : u.host;
    return '$host/${segs.join('/')}';
  }

  /// Appelé à chaque changement de page dans le lecteur.
  void setSeries(String url) {
    final key = seriesKey(url);
    if (key.isEmpty || key == _series) return;
    _series = key;
    _loading = _load(key);
  }

  Future<void> _load(String key) async {
    _recent = [];
    _seen = {};
    autoNames = [];
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('series:$key');
      if (raw == null || key != _series) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      _recent = (j['r'] as List? ?? []).cast<String>();
      _seen = (j['s'] as Map? ?? {}).map((k, v) => MapEntry(k as String, (v as num).toInt()));
      autoNames = (j['n'] as List? ?? []).cast<String>();
    } catch (_) {}
  }

  Future<void> _save() async {
    if (_series.isEmpty) return;
    try {
      if (_seen.length > 300) {
        final keep = _seen.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
        _seen = Map.fromEntries(keep.take(200));
      }
      final p = await SharedPreferences.getInstance();
      await p.setString('series:$_series',
          jsonEncode({'r': _recent, 's': _seen, 'n': autoNames}));
    } catch (_) {}
  }

  /// Oublie tout ce qui a été retenu pour la série en cours.
  Future<void> forgetSeries() async {
    _recent = [];
    _seen = {};
    autoNames = [];
    if (_series.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    await p.remove('series:$_series');
  }

  /// Retire un nom appris par erreur.
  Future<void> removeAutoName(String name) async {
    autoNames.remove(name);
    _seen.remove(name);
    await _save();
  }

  static const _notNames = {
    'ok', 'okay', 'hey', 'wow', 'hmm', 'stop', 'super', 'bravo', 'non', 'oui',
    'bon', 'allez', 'hein', 'merci', 'sorry', 'yes', 'boss', 'chef',
  };
  static final _word = RegExp(r"[A-Za-zÀ-ÿ'’]+");
  static final _capWord = RegExp(r'^[A-Z][a-zà-ÿ]+$');
  static final _sentenceStart = RegExp(r'[.!?…:«"“\-—–]$');

  /// Un mot écrit pareil en anglais et en français, avec une majuscule en
  /// plein milieu de phrase, c'est presque toujours un nom propre.
  void _learnNames(List<String> src, List<String> fr) {
    final srcWords = <String>{};
    for (final t in src) {
      for (final m in _word.allMatches(t)) {
        srcWords.add(m[0]!.toLowerCase());
      }
    }
    final onPage = <String>{};
    for (final t in fr) {
      for (final m in _word.allMatches(t)) {
        final w = m[0]!;
        if (w.length < 3 || !_capWord.hasMatch(w)) continue;
        final before = t.substring(0, m.start).trimRight();
        if (before.isEmpty || _sentenceStart.hasMatch(before)) continue;
        final low = w.toLowerCase();
        if (_notNames.contains(low) || !srcWords.contains(low)) continue;
        onPage.add(w);
      }
    }
    for (final w in onPage) {
      final n = (_seen[w] ?? 0) + 1;
      _seen[w] = n;
      if (n >= _learnAfter && !autoNames.contains(w) &&
          !keepNames.any((k) => k.$2.toLowerCase() == w.toLowerCase())) {
        autoNames.add(w);
      }
    }
  }

  /// Noms donnés par l'utilisateur + noms appris, les plus longs d'abord.
  List<(String, String)> get _allNames {
    final all = [...keepNames, ...autoNames.map((n) => (n, n))];
    all.sort((x, y) => y.$1.length.compareTo(x.$1.length));
    return all;
  }

  static List<(String, String)> parseNames(String raw) {
    final out = <(String, String)>[];
    for (final part in raw.split(RegExp(r'[,;\n]'))) {
      final p = part.trim();
      if (p.isEmpty) continue;
      final eq = p.indexOf('=');
      if (eq > 0) {
        final a = p.substring(0, eq).trim(), b = p.substring(eq + 1).trim();
        if (a.isNotEmpty) out.add((a, b.isEmpty ? a : b));
      } else {
        out.add((p, p));
      }
    }
    // Les plus longs d'abord, pour que "Rita Bradley" passe avant "Rita".
    out.sort((x, y) => y.$1.length.compareTo(x.$1.length));
    return out;
  }

  TranslateLanguage get _srcLang =>
      source == 'ja' ? TranslateLanguage.japanese : TranslateLanguage.english;

  Future<bool> isOfflineModelReady() async {
    final mgr = OnDeviceTranslatorModelManager();
    return await mgr.isModelDownloaded(TranslateLanguage.french.bcpCode) &&
        await mgr.isModelDownloaded(_srcLang.bcpCode);
  }

  /// Télécharge le modèle hors ligne de la langue choisie (une seule fois).
  Future<void> prepareOffline() {
    final src = source;
    return _modelReady[src] ??= _prepare(src);
  }

  Future<void> _prepare(String src) async {
    final srcLang = src == 'ja' ? TranslateLanguage.japanese : TranslateLanguage.english;
    final mgr = OnDeviceTranslatorModelManager();
    for (final lang in [srcLang, TranslateLanguage.french]) {
      if (!await mgr.isModelDownloaded(lang.bcpCode)) {
        await mgr.downloadModel(lang.bcpCode, isWifiRequired: false);
      }
    }
    _onDevice[src] = OnDeviceTranslator(
      sourceLanguage: srcLang,
      targetLanguage: TranslateLanguage.french,
    );
  }

  /// Traduit toutes les bulles d'une page, dans l'ordre de lecture.
  Future<PageTranslation> translatePage(List<String> texts) async {
    await _loading;
    final out = List<String?>.filled(texts.length, null);
    final todo = <int>[];
    for (var i = 0; i < texts.length; i++) {
      final hit = _cache['$source|${texts[i]}'];
      if (hit != null) {
        out[i] = hit;
      } else {
        todo.add(i);
      }
    }

    var engine = 'DeepL';
    if (todo.isNotEmpty && deeplKey.isNotEmpty) {
      try {
        final context = [..._recent, ...texts].join('\n');
        final asked = todo.map((i) => texts[i]).toList();
        final res = await _deepl(asked, context);
        for (var k = 0; k < todo.length; k++) {
          out[todo[k]] = res[k];
        }
        _learnNames(asked, res);
        todo.clear();
      } catch (_) {
        // DeepL indisponible (pas de réseau, quota atteint...) : on passe au hors ligne.
      }
    }

    if (todo.isNotEmpty) {
      engine = 'hors ligne';
      await prepareOffline();
      for (final i in todo) {
        try {
          out[i] = _restoreNamesOffline(await _onDevice[source]!.translateText(texts[i]));
        } catch (_) {
          out[i] = texts[i];
        }
      }
    }

    for (var i = 0; i < texts.length; i++) {
      // On ne garde en cache que les bonnes traductions : si DeepL revient,
      // la page sera retraduite proprement.
      if (engine == 'DeepL') _cache['$source|${texts[i]}'] = out[i]!;
    }
    _recent.addAll(texts);
    if (_recent.length > _keepRecent) _recent.removeRange(0, _recent.length - _keepRecent);
    await _save();
    return PageTranslation(out.cast<String>(), engine);
  }

  // ---------- DeepL ----------

  static String _esc(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  static String _unesc(String s) => s
      .replaceAll(RegExp(r'</?k>'), '')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');

  static final _latinName = RegExp(r'^[A-Za-zÀ-ÿ0-9 .\-]+$');

  /// Entoure les noms à garder d'une balise que DeepL ne traduit pas.
  String _protect(String text) {
    var s = _esc(text);
    for (final (from, to) in _allNames) {
      final pat = _latinName.hasMatch(from)
          ? RegExp('(?<![A-Za-zÀ-ÿ])${RegExp.escape(_esc(from))}(?![A-Za-zÀ-ÿ])',
              caseSensitive: false)
          : RegExp(RegExp.escape(_esc(from)));
      s = s.replaceAllMapped(pat, (_) => '<k>${_esc(to)}</k>');
    }
    return s;
  }

  /// Hors ligne, on ne peut pas protéger les noms : on remet au moins
  /// la bonne majuscule ("rita" -> "Rita").
  String _restoreNamesOffline(String s) {
    for (final (_, to) in _allNames) {
      if (!_latinName.hasMatch(to)) continue;
      s = s.replaceAllMapped(
          RegExp('(?<![A-Za-zÀ-ÿ])${RegExp.escape(to)}(?![A-Za-zÀ-ÿ])', caseSensitive: false),
          (_) => to);
    }
    return s;
  }

  Future<List<String>> _deepl(List<String> texts, String context) async {
    final out = <String>[];
    // DeepL accepte 50 textes par demande.
    for (var start = 0; start < texts.length; start += 50) {
      final end = (start + 50) > texts.length ? texts.length : start + 50;
      out.addAll(await _deeplChunk(texts.sublist(start, end), context));
    }
    return out;
  }

  Future<List<String>> _deeplChunk(List<String> texts, String context) async {
    final host = deeplKey.endsWith(':fx') ? 'api-free.deepl.com' : 'api.deepl.com';
    final ctx = context.length > 3000 ? context.substring(context.length - 3000) : context;
    final resp = await http
        .post(
          Uri.https(host, '/v2/translate'),
          headers: {
            'Authorization': 'DeepL-Auth-Key $deeplKey',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'text': texts.map(_protect).toList(),
            'source_lang': source == 'ja' ? 'JA' : 'EN',
            'target_lang': 'FR',
            // Le contexte aide DeepL à comprendre la scène ; il n'est pas traduit
            // ni compté dans le quota.
            'context': ctx,
            // Les personnages se tutoient la plupart du temps.
            'formality': 'prefer_less',
            'tag_handling': 'xml',
            'ignore_tags': ['k'],
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      throw Exception('DeepL ${resp.statusCode}');
    }
    final data = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final list = (data['translations'] as List)
        .map((t) => _unesc((t as Map<String, dynamic>)['text'] as String))
        .toList();
    if (list.length != texts.length) throw Exception('DeepL: réponse incomplète');
    return list;
  }
}
