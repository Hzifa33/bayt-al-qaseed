import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bayt_al_qaseed/core/utils/arabic_codec.dart';
import 'package:bayt_al_qaseed/core/utils/feeling_lexicon.dart';
import 'package:bayt_al_qaseed/core/widgets/bayt_ornaments.dart';
import 'package:bayt_al_qaseed/data/datasources/poetry_database.dart';
import 'package:bayt_al_qaseed/data/models/search_result.dart';
import 'package:bayt_al_qaseed/data/repositories/poetry_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

Uint8List _packArabicTest(String text) {
  final out = BytesBuilder(copy: false);
  for (final code in text.runes) {
    if (code < 0x7F) {
      out.addByte(code);
    } else if (code >= 0x0600 && code <= 0x067F) {
      out.addByte(0x80 | (code - 0x0600));
    } else {
      final bytes = utf8.encode(String.fromCharCode(code));
      out.addByte(0x7F);
      out.addByte(bytes.length);
      out.add(bytes);
    }
  }
  return out.toBytes();
}

void main() {
  group('ArabicCodec & Expanded Compact v6 Corpus', () {
    test('round-trips diacritized Arabic, ASCII tabs/newlines, and rare chars', () {
      const sample =
          'قِفا نَبكِ مِن ذِكرى حَبيبٍ وَمَنزِلِ\tبِسِقطِ اللِوى بَينَ الدَخولِ فَحَومَلِ\n'
          'إذا منحَتْك الطَّرْفَ «هندٌ» فإنها\tتَمُنُّ به والمَنحُ ليس بمِنّةِ';
      final packed = _packArabicTest(sample);
      final compressed = Uint8List.fromList(zlib.encode(packed));
      final restored = ArabicCodec.decodeCompressedText(compressed);
      expect(restored, equals(sample));
      expect(
        ArabicCodec.unpack(ArabicCodec.decodeBlock(packed, isRaw: true)),
        equals(sample),
      );
      expect(
        ArabicCodec.unpack(ArabicCodec.decodeBlock(compressed, isRaw: false)),
        equals(sample),
      );
    });

    test('PoetryRepository seamlessly reads Compact v6 blocks, themes, and feelings', () async {
      final tempDir = Directory.systemTemp.createTempSync('bayt_v6_test_');
      final dbPath = '${tempDir.path}/v6_test.db';
      try {
        final raw = sqlite3.open(dbPath);
        raw.execute('''
          CREATE TABLE eras (id INTEGER PRIMARY KEY, slug TEXT, name TEXT, display_order INTEGER, poet_count INTEGER, poem_count INTEGER);
          CREATE TABLE meters (id INTEGER PRIMARY KEY, slug TEXT, name TEXT, poem_count INTEGER);
          CREATE TABLE rhymes (id INTEGER PRIMARY KEY, name TEXT, letter TEXT, poem_count INTEGER);
          CREATE TABLE themes (id INTEGER PRIMARY KEY, slug TEXT, name TEXT, poem_count INTEGER);
          CREATE TABLE feelings (id INTEGER PRIMARY KEY, slug TEXT, name TEXT, wheel_term TEXT, parent_slug TEXT, verse_count INTEGER);
          CREATE TABLE poets (
            id INTEGER PRIMARY KEY, slug TEXT, era_id INTEGER, name TEXT,
            name_vocalized TEXT, name_norm TEXT, nickname TEXT,
            dates_hijri TEXT, dates_gregorian TEXT, has_avatar INTEGER,
            poem_count INTEGER, verse_count INTEGER, bio_z BLOB
          );
          CREATE TABLE content_blocks (id INTEGER PRIMARY KEY, data BLOB NOT NULL);
          CREATE TABLE poems (
            id INTEGER PRIMARY KEY, slug TEXT, poet_id INTEGER, era_id INTEGER,
            meter_id INTEGER, theme_id INTEGER, rhyme_id INTEGER, poem_type_id INTEGER,
            meter_note TEXT, title TEXT, title_norm TEXT, verse_count INTEGER,
            has_diacritics INTEGER, is_free_verse INTEGER,
            block_id INTEGER, offset INTEGER, length INTEGER
          );
          CREATE TABLE featured_verses (
            id INTEGER PRIMARY KEY AUTOINCREMENT, poem_id INTEGER, poet_id INTEGER,
            era_id INTEGER, verse_index INTEGER, verse_count INTEGER,
            sadr TEXT, ajuz TEXT, poet_name TEXT, era_name TEXT,
            category TEXT, tag TEXT
          );
          CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);
          CREATE VIRTUAL TABLE poems_title_fts USING fts5(title_norm, content='poems', content_rowid='id');
          CREATE VIRTUAL TABLE poems_body_fts USING fts5(body_norm, content='', detail=none);
          CREATE VIRTUAL TABLE poets_fts USING fts5(name_norm, content='poets', content_rowid='id');
        ''');

        raw.execute(
          "INSERT INTO eras VALUES (12, 'muasir', 'المعاصر', 12, 1, 1)",
        );
        raw.execute("INSERT INTO meters VALUES (1, 'alkamil', 'الكامل', 1)");
        raw.execute("INSERT INTO rhymes VALUES (1, 'تاء', 'ت', 1)");
        raw.execute("INSERT INTO themes VALUES (2, 'alnasib', 'النسيب', 1)");
        raw.execute(
          "INSERT INTO feelings VALUES (1, 'alsurur', 'السرور', 'Happy', NULL, 86418)",
        );
        raw.execute(
          "INSERT INTO feelings VALUES (2, 'almarah', 'المرح', 'Playful', 'alsurur', 8355)",
        );

        final bioBlob = Uint8List.fromList(
          zlib.encode(_packArabicTest('شاعرة أردنية معاصرة')),
        );
        raw.execute(
          "INSERT INTO poets VALUES (1, 'ZUqh', 12, 'مارية الرفاعي', 'مارية الرفاعي', 'ماريه الرفاعي', '', '', '', 0, 1, 2, ?)",
          [bioBlob],
        );

        const body =
            'إذا منحَتْك الطَّرْفَ هندٌ فإنها\tتَمُنُّ به والمَنحُ ليس بمِنّةِ\n'
            'فَإِنَّ الهَوى شَوقٌ وَسُرورٌ\tيُضِيءُ الدُّجى في كُلِّ لَيلَةٍ\n'
            'سَئِمتُ تَكاليفَ الحَياةِ وَمَن يَعِش\tثَمانينَ حَولاً لا أَبا لَكَ يَسأَمِ\n'
            'وَأَنَّ فُؤادَ المُؤمِنِ الصّابِرِ\tكَلُؤلُؤِ بَحرٍ في دُجى اللَّيلِ';
        final packed = _packArabicTest(body);
        final blockBlob = Uint8List.fromList(zlib.encode(packed));
        raw.execute('INSERT INTO content_blocks VALUES (1, ?)', [blockBlob]);
        raw.execute(
          "INSERT INTO poems VALUES (1, 'abc', 1, 12, 1, 2, 1, 1, '', 'إذا منحتك الطرف هند', 'اذا منحتك الطرف هند', 4, 1, 0, 1, 0, ?)",
          [packed.length],
        );
        raw.execute(
          "INSERT INTO poems_title_fts(poems_title_fts) VALUES('rebuild')",
        );
        raw.execute(
          "INSERT INTO poems_body_fts(rowid, body_norm) VALUES (1, 'اذا منحتك الطرف هند فانها تمن به والمنح ليس بمنه فان الهوي شوق وسرور يضيء الدجي في كل ليله سئمت تكاليف الحياه ومن يعش ثمانين حولا لا ابا لك يسام وان فؤاد المؤمن الصابر كلؤلؤ بحر في دجي الليل')",
        );
        raw.execute("INSERT INTO poets_fts(poets_fts) VALUES('rebuild')");
        raw.execute(
          "INSERT INTO metadata VALUES ('poem_count', '1'), ('poet_count', '1'), ('verse_count', '2'), ('era_count', '1'), ('meter_count', '1'), ('rhyme_count', '1'), ('theme_count', '1')",
        );
        raw.dispose();

        final db = PoetryDatabase.openPath(dbPath);
        final repo = PoetryRepository(db);
        expect(repo.isExpandedCorpus, isTrue);
        expect(repo.hasThemes, isTrue);
        expect(repo.hasFeelings, isTrue);

        final poet = repo.getPoetById(1);
        expect(poet?.bio, equals('شاعرة أردنية معاصرة'));

        final poem = repo.getPoemById(1);
        expect(poem, isNotNull);
        expect(poem!.verses.length, equals(4));
        expect(poem.verses.first.sadr, contains('هندٌ'));
        expect(poem.rhymeName, equals('ت'));

        final themes = repo.getThemes();
        expect(themes.length, equals(1));
        expect(repo.getPoemsByTheme(2).length, equals(1));

        final tree = repo.getFeelingsTree();
        expect(tree.length, equals(1));
        expect(tree.first.children.length, equals(1));
        expect(repo.getPoemsByFeeling(tree.first).isNotEmpty, isTrue);

        final feelingHits = await repo.getFeelingVerseHitsAsync(tree.first);
        expect(feelingHits.hits.length, equals(1));
        expect(feelingHits.totalMatchedPoems, greaterThanOrEqualTo(1));
        expect(feelingHits.hits.first.matchedVerseIndex, equals(1));
        expect(feelingHits.hits.first.matchedSadr, contains('سُرورٌ'));

        final asyncPoets = await repo.getPoetsAsync(limit: 10, offset: 0);
        expect(asyncPoets.length, equals(1));
        expect(asyncPoets.first.name, equals('مارية الرفاعي'));

        final searchRes = repo.search(rawQuery: 'منحتك');
        expect(searchRes.poems.length, equals(1));

        // Full-body FTS5 (detail=none) finds a phrase that appears ONLY inside verse 2 (not title!)
        final bodySearchRes = repo.search(rawQuery: 'يضيء الدجى');
        expect(bodySearchRes.poems.length, equals(1));
        expect(bodySearchRes.poems.first.matchedVerseIndex, equals(1));

        // Regression test: hamza-on-ya (ئ) and hamza-on-waw (ؤ) MUST match identically!
        final hamzaYaRes = repo.search(rawQuery: 'سئمت تكاليف');
        expect(hamzaYaRes.poems.length, equals(1));
        expect(hamzaYaRes.poems.first.matchedVerseIndex, equals(2));

        final hamzaWawRes = repo.search(rawQuery: 'فؤاد المؤمن');
        expect(hamzaWawRes.poems.length, equals(1));
        expect(hamzaWawRes.poems.first.matchedVerseIndex, equals(3));

        // Same-verse flexible search matches words across opposite hemistichs + Arabic prefixes
        final sameVerseRes = repo.search(
          rawQuery: 'فؤاد بحر',
          filter: const SearchFilter(
            matchMode: SearchMatchMode.sameVerse,
            matchPartialWords: true,
          ),
        );
        expect(sameVerseRes.poems.length, equals(1));
        expect(sameVerseRes.poems.first.matchedVerseIndex, equals(3));

        // Async poet detail bundle & async poet poems loader
        final bundle = await repo.getPoetDetailBundleAsync(1);
        expect(bundle.poet?.id, equals(1));
        expect(bundle.poet?.bio, equals('شاعرة أردنية معاصرة'));
        expect(bundle.meters.length, equals(1));
        expect(bundle.rhymes.length, equals(1));
        expect(bundle.poems.length, equals(1));

        final asyncPoetPoems = await repo.getPoemsForPoetAsync(1);
        expect(asyncPoetPoems.length, equals(1));

        // Poet search without definite article "ال" finds "مارية الرفاعي"
        final poetNoAl = repo.getPoets(filterQuery: 'رفاعي');
        expect(poetNoAl.length, equals(1));
        expect(poetNoAl.first.id, equals(1));

        final searchPoetNoAl = repo.search(rawQuery: 'رفاعي', poetLimit: 5);
        expect(searchPoetNoAl.poets.length, equals(1));
        expect(searchPoetNoAl.poets.first.id, equals(1));
        db.dispose();
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('ArabicPackedMatcher matches diacritics, Farsi chars, ligatures, and Mukhammas stanzas', () {
      const text =
          'أَلَستَ وَعَدتَني يَا قَلْبُ إِنِّي\tإِذا ما تُبتُ عَن لَيلى تَتوبُ\n'
          'تُری\u061c یا نَفسُ ما ذَنبي\tوَﻻ أَنسى کَلامَ الحُبِّ';
      final packed = _packArabicTest(text);
      final matcher = ArabicPackedMatcher();

      expect(
        matcher.couldMatchExactSequence(
          packed,
          0,
          packed.length,
          ArabicPackedMatcher.packNormalized('يا قلب اني'),
          wholeWord: true,
        ),
        isTrue,
      );
      expect(
        matcher.couldMatchExactSequence(
          packed,
          0,
          packed.length,
          ArabicPackedMatcher.packNormalized('تري يا نفس ما ذنبي'),
          wholeWord: false,
        ),
        isTrue,
      );
      expect(
        matcher.couldMatchExactSequence(
          packed,
          0,
          packed.length,
          ArabicPackedMatcher.packNormalized('ولا انسي كلام الحب'),
          wholeWord: true,
        ),
        isTrue,
      );
      expect(
        matcher.couldMatchSameVerse(
          packed,
          0,
          packed.length,
          [
            ArabicPackedMatcher.packNormalized('وعدتني'),
            ArabicPackedMatcher.packNormalized('ليلي'),
          ],
          wholeWord: true,
        ),
        isTrue,
      );
      expect(
        matcher.couldMatchExactSequence(
          packed,
          0,
          packed.length,
          ArabicPackedMatcher.packNormalized('عبارة غير موجودة'),
          wholeWord: false,
        ),
        isFalse,
      );
    });

    test('Regression: "يا قلب اني" and similar common phrases never return 0 behind >1,600 decoy poems', () {
      final tempDir = Directory.systemTemp.createTempSync('bayt_recall_test_');
      final dbPath = '${tempDir.path}/recall_test.db';
      try {
        final raw = sqlite3.open(dbPath);
        raw.execute('''
          CREATE TABLE eras (id INTEGER PRIMARY KEY, slug TEXT, name TEXT, display_order INTEGER, poet_count INTEGER, poem_count INTEGER);
          CREATE TABLE meters (id INTEGER PRIMARY KEY, slug TEXT, name TEXT, poem_count INTEGER);
          CREATE TABLE rhymes (id INTEGER PRIMARY KEY, name TEXT, letter TEXT, poem_count INTEGER);
          CREATE TABLE themes (id INTEGER PRIMARY KEY, slug TEXT, name TEXT, poem_count INTEGER);
          CREATE TABLE poets (
            id INTEGER PRIMARY KEY, slug TEXT, era_id INTEGER, name TEXT,
            name_vocalized TEXT, name_norm TEXT, nickname TEXT,
            dates_hijri TEXT, dates_gregorian TEXT, has_avatar INTEGER,
            poem_count INTEGER, verse_count INTEGER, bio_z BLOB
          );
          CREATE TABLE content_blocks (id INTEGER PRIMARY KEY, data BLOB NOT NULL);
          CREATE TABLE poems (
            id INTEGER PRIMARY KEY, slug TEXT, poet_id INTEGER, era_id INTEGER,
            meter_id INTEGER, theme_id INTEGER, rhyme_id INTEGER, poem_type_id INTEGER,
            meter_note TEXT, title TEXT, title_norm TEXT, verse_count INTEGER,
            has_diacritics INTEGER, is_free_verse INTEGER,
            block_id INTEGER, offset INTEGER, length INTEGER
          );
          CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);
          CREATE VIRTUAL TABLE poems_title_fts USING fts5(title_norm, content='poems', content_rowid='id');
          CREATE VIRTUAL TABLE poems_body_fts USING fts5(body_norm, content='', detail=none);
          CREATE VIRTUAL TABLE poets_fts USING fts5(name_norm, content='poets', content_rowid='id');
        ''');

        raw.execute("INSERT INTO eras VALUES (5, 'abbasi', 'العباسي', 5, 1, 1703)");
        raw.execute("INSERT INTO meters VALUES (1, 'alwafir', 'الوافر', 1703)");
        raw.execute("INSERT INTO rhymes VALUES (1, 'baa', 'ب', 1703)");
        raw.execute("INSERT INTO themes VALUES (1, 'ghazal', 'الغزل', 1703)");
        raw.execute(
          "INSERT INTO poets VALUES (1, 'p1', 5, 'أبو الطيب المتنبي', 'أبو الطيب المتنبي', 'ابو الطيب المتنبي', '', '', '', 0, 1703, 5000, NULL)",
        );
        raw.execute(
          "INSERT INTO metadata VALUES ('content_blocks_codec', 'raw')",
        );

        // 1,650 long decoy poems (verse_count=100, diacritized) containing "يا", "قلب", "اني"
        // in SEPARATE verses so old LIMIT-1407 search returned 0!
        const decoyBody =
            'يا صاحبي خذ من الأيام عبرتها\tفالعمر يمضي كما تمضي السحابات\n'
            'في القلب شوق عظيم ليس يطفئه\tإلا اللقاء فهذي كل آياتي\n'
            'إني لأرجو من الرحمن مغفرة\tتمحو الذنوب وتهدي كل خطواتي';
        final decoyBytes = _packArabicTest(decoyBody);

        const realBody1 =
            'أَلَستَ وَعَدتَني يَا قَلْبُ أَنِّي\tإِذا ما تُبتُ عَن لَيلى تَتوبُ\n'
            'فَها أَنا تائِبٌ عَن حُبِّ لَيلى\tفَما لَكَ كُلَّما ذُكِرَت تَذوبُ';
        final realBytes1 = _packArabicTest(realBody1);

        const realBody2 =
            'أَتُراكَ تَصدُرُ مِن مَناهِلِ وَصلِها\tيا قَلبُ إِنِّي لا إِخالُكَ تَصدُرُ';
        final realBytes2 = _packArabicTest(realBody2);

        const farsiBody = 'وأسأل نفسي الحيرى\tتُری يا نفس ما ذنبي';
        final farsiBytes = _packArabicTest(farsiBody);

        // Pack into raw content_blocks
        raw.execute('INSERT INTO content_blocks VALUES (1, ?)', [decoyBytes]);
        final realBlock = BytesBuilder(copy: false)
          ..add(realBytes1)
          ..add(realBytes2)
          ..add(farsiBytes);
        raw.execute('INSERT INTO content_blocks VALUES (2, ?)', [
          realBlock.toBytes(),
        ]);

        raw.execute('BEGIN');
        final pStmt = raw.prepare(
          'INSERT INTO poems VALUES (?, ?, 1, 5, 1, 1, 1, 1, \'\', ?, ?, ?, 1, 0, ?, ?, ?)',
        );
        final ftsStmt = raw.prepare(
          'INSERT INTO poems_body_fts(rowid, body_norm) VALUES (?, ?)',
        );
        const decoyNorm =
            'يا صاحبي خذ من الايام عبرتها فالعمر يمضي كما تمضي السحابات في القلب شوق عظيم ليس يطفئه الا اللقاء فهذي كل اياتي اني لارجو من الرحمن مغفره تمحو الذنوب وتهدي كل خطواتي';
        for (var i = 1; i <= 1650; i++) {
          pStmt.execute([
            i,
            'd$i',
            'قصيدة $i',
            'قصيده $i',
            100,
            1,
            0,
            decoyBytes.length,
          ]);
          ftsStmt.execute([i, decoyNorm]);
        }

        // Insert the real short poems AFTER all 1,650 long decoys
        pStmt.execute([
          1651,
          'r1',
          'قصيدة ليلى',
          'قصيده ليلي',
          2,
          2,
          0,
          realBytes1.length,
        ]);
        ftsStmt.execute([
          1651,
          'الست وعدتني يا قلب اني اذا ما تبت عن ليلي تتوب فها انا تائب عن حب ليلي فما لك كلما ذكرت تذوب',
        ]);

        pStmt.execute([
          1652,
          'r2',
          'أتراك تصدر',
          'اتراك تصدر',
          1,
          2,
          realBytes1.length,
          realBytes2.length,
        ]);
        ftsStmt.execute([
          1652,
          'اتراك تصدر من مناهل وصلها يا قلب اني لا اخالك تصدر',
        ]);

        // Simulate legacy v9 Farsi-Yeh index split ("تُری" indexed as "تر" instead of "تري")
        pStmt.execute([
          1653,
          'r3',
          'وأسأل نفسي',
          'واسال نفسي',
          1,
          2,
          realBytes1.length + realBytes2.length,
          farsiBytes.length,
        ]);
        ftsStmt.execute([1653, 'واسال نفسي الحيري تر يا نفس ما ذنبي']);

        pStmt.dispose();
        ftsStmt.dispose();
        raw.execute(
          "INSERT INTO poems_title_fts(poems_title_fts) VALUES('rebuild')",
        );
        raw.execute("INSERT INTO poets_fts(poets_fts) VALUES('rebuild')");
        raw.execute('COMMIT');
        raw.dispose();

        final db = PoetryDatabase.openPath(dbPath);
        final repo = PoetryRepository(db);

        // 1. Exact user-reported bug: "يا قلب اني" MUST find BOTH real poems despite 1,650 decoys!
        final yaQalbInni = repo.search(rawQuery: 'يا قلب اني', poetLimit: 0);
        expect(yaQalbInni.poems.map((h) => h.poemId).toSet(), equals({1651, 1652}));

        // 2. 1-char first token ("ا قلب اني") -> matches BOTH real poems!
        final shortFirst = repo.search(rawQuery: 'ا قلب اني', poetLimit: 0);
        expect(shortFirst.poems.map((h) => h.poemId).toSet(), equals({1651, 1652}));

        // 3. 1-char last token ("يا قلب ا") -> matches BOTH real poems!
        final shortLast = repo.search(rawQuery: 'يا قلب ا', poetLimit: 0);
        expect(shortLast.poems.map((h) => h.poemId).toSet(), equals({1651, 1652}));

        // 4. Mid-word first token fallback ("تني يا قلب اني") -> matches poem 1651!
        final midWordFallback = repo.search(
          rawQuery: 'تني يا قلب اني',
          poetLimit: 0,
        );
        expect(midWordFallback.poems.map((h) => h.poemId), equals([1651]));

        // 5. Farsi-Yeh first-token fallback ("ترى يا نفس ما ذنبي") -> matches poem 1653!
        final farsiFallback = repo.search(
          rawQuery: 'ترى يا نفس ما ذنبي',
          poetLimit: 0,
        );
        expect(farsiFallback.poems.map((h) => h.poemId), equals([1653]));

        // 6. Single 1-char query ("ا") uses direct scan & returns cleanly with hasMore!
        final singleChar = repo.search(rawQuery: 'ا', poemLimit: 5, poetLimit: 0);
        expect(singleChar.poems.length, equals(5));
        expect(singleChar.hasMore, isTrue);

        db.dispose();
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('PoetGender accurately classifies female and male Arab poets', () {
      expect(PoetGender.isFemale(poetName: 'مارية الرفاعي'), isTrue);
      expect(PoetGender.isFemale(poetName: 'ماري عجمي'), isTrue);
      expect(PoetGender.isFemale(poetName: 'آسية العماري'), isTrue);
      expect(PoetGender.isFemale(poetName: 'نازك الملائكة'), isTrue);
      expect(PoetGender.isFemale(poetName: 'فدوى طوقان'), isTrue);
      expect(PoetGender.isFemale(poetName: 'سعاد الصباح'), isTrue);
      expect(PoetGender.isFemale(poetName: 'الخنساء'), isTrue);

      expect(PoetGender.isFemale(poetName: 'حذيفة العماري'), isFalse);
      expect(PoetGender.isFemale(poetName: 'عنترة بن شداد'), isFalse);
      expect(PoetGender.isFemale(poetName: 'أسامة بن منقذ'), isFalse);
      expect(PoetGender.isFemale(poetName: 'حمزة شحاتة'), isFalse);
      expect(PoetGender.isFemale(poetName: 'ماريو ريلي'), isFalse);
      expect(PoetGender.isFemale(poetName: 'أمل دنقل'), isFalse);
      expect(PoetGender.isFemale(poetName: 'شمس الدين النواجي'), isFalse);
      expect(PoetGender.isFemale(poetName: 'صباح الحكيم'), isFalse);
    });

    test('FeelingLexicon & PoemRhymeBadge handle sub-feelings and rhymes', () {
      final k1 = FeelingLexicon.keywordsFor('alsabwa', 'الصبوة');
      final k2 = FeelingLexicon.keywordsFor('alabath', 'العبث');
      expect(k1, isNotEmpty);
      expect(k2, isNotEmpty);
      expect(k1.first, isNot(equals(k2.first)));

      expect(PoemRhymeBadge.hasSingleRhymeLetter('ر'), isTrue);
      expect(PoemRhymeBadge.hasSingleRhymeLetter('ة'), isTrue);
      expect(PoemRhymeBadge.hasSingleRhymeLetter('متعددة'), isFalse);
      expect(PoemRhymeBadge.hasSingleRhymeLetter('غير محددة'), isFalse);
      expect(PoemRhymeBadge.hasSingleRhymeLetter(''), isFalse);
    });
  });
}
