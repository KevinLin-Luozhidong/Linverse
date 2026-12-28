class BriefingItem {
  const BriefingItem({
    required this.title,
    required this.body,
    required this.sourceName,
    this.sourceUrl,
  });

  final String title;
  final String body;
  final String sourceName;
  final String? sourceUrl;
}

class BriefingSection {
  const BriefingSection(this.name, this.items);

  final String name;
  final List<BriefingItem> items;
}

class DailyBriefing {
  const DailyBriefing({
    required this.date,
    required this.title,
    required this.sections,
  });

  final String date;
  final String title;
  final List<BriefingSection> sections;
}

typedef WeatherHero = ({String place, String condition, num tempC, String sub});
typedef SunTimes = ({
  String sunrise,
  String sunset,
  String daylight,
  num? nightLowC,
});
typedef WeatherTile = ({
  String label,
  String value,
  String unit,
  String badge,
  String note,
  num? bar,
  num? compassDeg,
  num? markerPct,
});
typedef LifeIndex = ({
  String name,
  String level,
  String text,
  bool hot,
  num? bar,
});
typedef Forecast = ({
  String dateLabel,
  String weekday,
  bool today,
  String icon,
  String condition,
  num hiC,
  num loC,
  String uv,
  String uvLabel,
  num windKmh,
  String windDir,
  String note,
});
typedef Trip = ({
  String dayLabel,
  String theme,
  String title,
  String body,
  List<String> stops,
});
typedef EventMeta = ({String key, String value, String? countdownTo});
typedef BoardEvent = ({
  String dateLabel,
  String weekLabel,
  String title,
  String badge,
  bool next,
  List<EventMeta> meta,
});
typedef TravelAdvice = ({String title, String text});

class ShantouBoard {
  const ShantouBoard({
    required this.date,
    this.weekday = '',
    this.hero,
    this.sun,
    this.tiles = const [],
    this.life = const [],
    this.lifeSub = '',
    this.forecast = const [],
    this.trips = const [],
    this.tripsSub = '',
    this.events = const [],
    this.eventsSub = '',
    this.eventsNote = '',
    this.advice = const [],
    this.foot = '',
  });

  final String date, weekday, lifeSub, tripsSub, eventsSub, eventsNote, foot;
  final WeatherHero? hero;
  final SunTimes? sun;
  final List<WeatherTile> tiles;
  final List<LifeIndex> life;
  final List<Forecast> forecast;
  final List<Trip> trips;
  final List<BoardEvent> events;
  final List<TravelAdvice> advice;
}

abstract interface class BriefingRepository {
  Future<DailyBriefing?> latestBriefing();
  Future<ShantouBoard?> latestShantouBoard();
}

class BriefingUnavailable implements Exception {}

class UnavailableBriefingRepository implements BriefingRepository {
  const UnavailableBriefingRepository();

  @override
  Future<DailyBriefing?> latestBriefing() async => throw BriefingUnavailable();

  @override
  Future<ShantouBoard?> latestShantouBoard() async =>
      throw BriefingUnavailable();
}
