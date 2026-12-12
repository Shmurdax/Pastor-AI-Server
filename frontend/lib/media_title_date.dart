/// Sermon date the media library uses for month/year filters and for
/// newest/oldest order.
///
/// Titles such as "January 4" and "Copy of January 4" name the session.
/// Vimeo `published_at` is the recording or upload timestamp, so a January 4
/// session can be stored as December 27.
class MediaFilterDate implements Comparable<MediaFilterDate> {
  const MediaFilterDate({
    required this.year,
    required this.month,
    required this.day,
  });

  final int year;
  final int month;
  final int day;

  @override
  int compareTo(MediaFilterDate other) {
    final byYear = year.compareTo(other.year);
    if (byYear != 0) return byYear;
    final byMonth = month.compareTo(other.month);
    if (byMonth != 0) return byMonth;
    return day.compareTo(other.day);
  }
}

class SermonTitleDate {
  const SermonTitleDate({required this.month, required this.day, this.year});

  final int month;
  final int day;
  final int? year;
}

const _monthNumbers = {
  'january': 1,
  'jan': 1,
  'february': 2,
  'feb': 2,
  'march': 3,
  'mar': 3,
  'april': 4,
  'apr': 4,
  'may': 5,
  'june': 6,
  'jun': 6,
  'july': 7,
  'jul': 7,
  'august': 8,
  'aug': 8,
  'september': 9,
  'sep': 9,
  'sept': 9,
  'october': 10,
  'oct': 10,
  'november': 11,
  'nov': 11,
  'december': 12,
  'dec': 12,
};

/// Same shape as the backend sermon-date matcher: month, day, optional year.
final _sermonDatePattern = RegExp(
  '(?:copy\\s+of\\s+)?'
  '(january|february|march|april|may|june|july|august|september|october|november|december|'
  'jan|feb|mar|apr|jun|jul|aug|sep|sept|oct|nov|dec)'
  r'[\s_\-]+(\d{1,2})(?:st|nd|rd|th)?'
  r'(?:[\s_\-,]+(\d{4}))?'
  r'(?!\d)',
  caseSensitive: false,
);

SermonTitleDate? sermonTitleDate(String title) {
  final match = _sermonDatePattern.firstMatch(title);
  if (match == null) return null;
  final month = _monthNumbers[match.group(1)!.toLowerCase()];
  if (month == null) return null;
  final day = int.parse(match.group(2)!);
  if (day < 1 || day > 31) return null;
  final yearRaw = match.group(3);
  int? year;
  if (yearRaw != null) {
    final parsed = int.parse(yearRaw);
    if (parsed >= 1900 && parsed <= 2100) year = parsed;
  }
  return SermonTitleDate(month: month, day: day, year: year);
}

/// Sermon date for one library video.
///
/// A title with a month and day supplies those. A year in the title supplies
/// the year. Otherwise the year stays on [publishedAt], except when the title
/// is January and the stored date is December: that session is the following
/// January (recorded December 27, titled January 4). Titles with no sermon
/// date keep the stored calendar day.
MediaFilterDate mediaFilterDate({
  required String title,
  required DateTime publishedAt,
}) {
  final parsed = sermonTitleDate(title);
  if (parsed == null) {
    return MediaFilterDate(
      year: publishedAt.year,
      month: publishedAt.month,
      day: publishedAt.day,
    );
  }
  var year = parsed.year ?? publishedAt.year;
  if (parsed.year == null &&
      parsed.month == DateTime.january &&
      publishedAt.month == DateTime.december) {
    year = publishedAt.year + 1;
  }
  return MediaFilterDate(year: year, month: parsed.month, day: parsed.day);
}

/// Negative when [a] is the earlier sermon. Same sermon dates fall back to
/// the stored timestamps.
int compareSermonChronology({
  required String aTitle,
  required DateTime aPublishedAt,
  required String bTitle,
  required DateTime bPublishedAt,
}) {
  final compared = mediaFilterDate(title: aTitle, publishedAt: aPublishedAt)
      .compareTo(mediaFilterDate(title: bTitle, publishedAt: bPublishedAt));
  if (compared != 0) return compared;
  return aPublishedAt.compareTo(bPublishedAt);
}
