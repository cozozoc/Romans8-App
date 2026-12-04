import 'dart:convert';
import 'package:flutter/services.dart';
import '../models/bible_book.dart';

class BibleRepository {
  List<BibleBook>? _cache;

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
}
