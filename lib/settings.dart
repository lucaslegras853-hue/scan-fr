import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class Favorite {
  final String title;
  final String url;
  const Favorite(this.title, this.url);

  Map<String, String> toJson() => {'title': title, 'url': url};
  static Favorite fromJson(Map<String, dynamic> j) =>
      Favorite(j['title'] as String? ?? '', j['url'] as String? ?? '');
}

/// Réglages simples gardés sur le téléphone.
class Settings {
  static const _kFavs = 'favs';
  static const _kDeepl = 'deepl_key';
  static const _kLast = 'last_url';
  static const _kLang = 'source_lang';
  static const _kNames = 'keep_names';

  static Future<String> keepNames() async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_kNames) ?? '';
  }

  static Future<void> setKeepNames(String names) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kNames, names.trim());
  }

  static Future<List<Favorite>> favorites() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_kFavs);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Favorite.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveFavorites(List<Favorite> favs) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kFavs, jsonEncode(favs.map((f) => f.toJson()).toList()));
  }

  static Future<String> deeplKey() async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_kDeepl) ?? '';
  }

  static Future<void> setDeeplKey(String key) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kDeepl, key.trim());
  }

  static Future<String> lastUrl() async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_kLast) ?? '';
  }

  static Future<void> setLastUrl(String url) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kLast, url);
  }

  static Future<String> sourceLang() async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_kLang) ?? 'en';
  }

  static Future<void> setSourceLang(String lang) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kLang, lang);
  }
}
