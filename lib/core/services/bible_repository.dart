import 'dart:convert';
import 'package:flutter/services.dart';
import '../models/bible_book.dart';

class BibleRepository {
  List<BibleBook>? _cache;
  List<KrvBook>? _krvCache;
  String krvAttribution =
      '성경전서 개역한글판 © 대한성서공회 1961 (2011.12.31 저작재산권 보호기간 소멸)';

  Future<List<BibleBook>> loadBooks() async {
    if (_cache != null) return _cache!;
    final raw = await rootBundle.loadString('assets/data/bible_memorize.json');
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final list = (decoded['books'] as List<dynamic>)
        .map((item) => BibleBook.fromJson(item as Map<String, dynamic>))
        .toList();
    _cache = list;
    return list;
  }

  Future<List<KrvBook>> loadKrvBible() async {
    if (_krvCache != null) return _krvCache!;
    final raw = await rootBundle.loadString('assets/data/bible_krv_1961.json');
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final source = decoded['source'] as String?;
    if (source != null && source.isNotEmpty) {
      krvAttribution = source;
    }
    final list = (decoded['books'] as List<dynamic>)
        .map((row) => KrvBook.fromCompactList(row as List<dynamic>))
        .toList();
    _krvCache = list;
    return list;
  }
}
