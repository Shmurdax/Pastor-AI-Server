import 'package:flutter_application_1/media_title_date.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sermon titles yield month and day', () {
    expect(sermonTitleDate('April 10')?.month, 4);
    expect(sermonTitleDate('April 10')?.day, 10);
    expect(sermonTitleDate('Copy of January 4')?.month, 1);
    expect(sermonTitleDate('Copy of January 4')?.day, 4);
    expect(sermonTitleDate('january 4th')?.day, 4);
    expect(sermonTitleDate('Walk Through the Word — January 4')?.month, 1);
    expect(sermonTitleDate('april_10_v1_240p.mp4')?.month, 4);
    expect(sermonTitleDate('May 15, 2026')?.year, 2026);
    expect(sermonTitleDate('May 15_2026')?.year, 2026);
    expect(sermonTitleDate('February 2024'), isNull);
    expect(sermonTitleDate('faith_that_moves.mp4'), isNull);
  });

  test('January 4 recorded in December filters as the next January', () {
    final when = mediaFilterDate(
      title: 'January 4',
      publishedAt: DateTime(2025, 12, 27),
    );
    expect(when.month, 1);
    expect(when.year, 2026);
  });

  test('Copy of January 4 uses the title month', () {
    final when = mediaFilterDate(
      title: 'Copy of January 4',
      publishedAt: DateTime(2025, 12, 27, 18),
    );
    expect(when.month, 1);
    expect(when.year, 2026);
  });

  test('a year written in the title wins over the stored date', () {
    final when = mediaFilterDate(
      title: 'May 15, 2024',
      publishedAt: DateTime(2026, 12, 27),
    );
    expect(when.month, 5);
    expect(when.year, 2024);
  });

  test('January titled and stored in January keeps that year', () {
    final when = mediaFilterDate(
      title: 'January 4',
      publishedAt: DateTime(2026, 1, 4),
    );
    expect(when.month, 1);
    expect(when.year, 2026);
  });

  test('titles without a sermon date keep the stored month and year', () {
    final when = mediaFilterDate(
      title: 'Welcome to Media',
      publishedAt: DateTime(2026, 8, 12),
    );
    expect(when.month, 8);
    expect(when.year, 2026);
    expect(when.day, 12);
  });

  test('oldest sermon order is January 1, January 2, then January 10', () {
    final ordered = [
      ('January 10', DateTime(2026, 1, 5)),
      ('January 1', DateTime(2026, 3, 1)),
      ('January 2', DateTime(2025, 12, 20)),
    ]..sort(
        (a, b) => compareSermonChronology(
          aTitle: a.$1,
          aPublishedAt: a.$2,
          bTitle: b.$1,
          bPublishedAt: b.$2,
        ),
      );
    expect(ordered.map((item) => item.$1).toList(), [
      'January 1',
      'January 2',
      'January 10',
    ]);
  });
}
