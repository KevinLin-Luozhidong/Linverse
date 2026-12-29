import '../api/http_api_client.dart';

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


/// 真实早报仓储：GET /api/briefings、GET /api/shantou?region=shantou，
/// 字段逐项对齐原站 api.ts 的 DailyBriefing/ShantouBoardPayload。
/// 后端无数据返回 null（原站空态），不编假早报。
class HttpBriefingRepository implements BriefingRepository {
  HttpBriefingRepository(this.client);

  final HttpApiClient client;

  static String _s(Object? v) => v is String ? v : '';
  static num _n(Object? v) => v is num ? v : 0;
  static List<Map<dynamic, dynamic>> _maps(Object? v) => [
    if (v is List)
      for (final e in v)
        if (e is Map) e,
  ];

  @override
  Future<DailyBriefing?> latestBriefing() async {
    final data = await client.get('/briefings');
    if (data == null) return null;
    if (data is! Map) throw BriefingUnavailable();
    return DailyBriefing(
      date: _s(data['date']),
      title: _s(data['title']),
      sections: [
        for (final section in _maps(data['sections']))
          BriefingSection(_s(section['name']), [
            for (final item in _maps(section['items']))
              BriefingItem(
                title: _s(item['title']),
                body: _s(item['body']),
                sourceName: _s(item['source_name']),
                sourceUrl: _s(item['source_url']).isEmpty
                    ? null
                    : _s(item['source_url']),
              ),
          ]),
      ],
    );
  }

  @override
  Future<ShantouBoard?> latestShantouBoard() async {
    final data = await client.get('/shantou?region=shantou');
    if (data == null) return null;
    if (data is! Map) throw BriefingUnavailable();
    // 原站 ShantouBoard {date, payload}，payload 内再带 date/weekday/foot。
    final payload = data['payload'] is Map
        ? data['payload'] as Map
        : data;
    final hero = payload['hero'] is Map ? payload['hero'] as Map : null;
    final sun = payload['sun'] is Map ? payload['sun'] as Map : null;
    final life = payload['life'] is Map ? payload['life'] as Map : null;
    final trips = payload['trips'] is Map ? payload['trips'] as Map : null;
    final events = payload['events'] is Map
        ? payload['events'] as Map
        : null;
    return ShantouBoard(
      date: _s(payload['date']).isNotEmpty
          ? _s(payload['date'])
          : _s(data['date']),
      weekday: _s(payload['weekday']),
      hero: hero == null
          ? null
          : (
              place: _s(hero['place']),
              condition: _s(hero['condition']),
              tempC: _n(hero['temp_c']),
              sub: _s(hero['sub']),
            ),
      sun: sun == null
          ? null
          : (
              sunrise: _s(sun['sunrise']),
              sunset: _s(sun['sunset']),
              daylight: _s(sun['daylight']),
              nightLowC: sun['night_low_c'] is num
                  ? sun['night_low_c'] as num
                  : null,
            ),
      tiles: [
        for (final t in _maps(payload['tiles']))
          (
            label: _s(t['label']),
            value: _s(t['value']),
            unit: _s(t['unit']),
            badge: _s(t['badge']),
            note: _s(t['note']),
            bar: t['bar'] is num ? t['bar'] as num : null,
            compassDeg: t['compass_deg'] is num
                ? t['compass_deg'] as num
                : null,
            markerPct: t['marker_pct'] is num ? t['marker_pct'] as num : null,
          ),
      ],
      life: [
        for (final item in _maps(life?['items']))
          (
            name: _s(item['name']),
            level: _s(item['level']),
            text: _s(item['text']),
            hot: item['hot'] == true,
            bar: item['bar'] is num ? item['bar'] as num : null,
          ),
      ],
      lifeSub: _s(life?['sub']),
      forecast: [
        for (final f in _maps(payload['forecast']))
          (
            dateLabel: _s(f['date_label']),
            weekday: _s(f['weekday']),
            today: f['today'] == true,
            icon: _s(f['icon']),
            condition: _s(f['condition']),
            hiC: _n(f['hi_c']),
            loC: _n(f['lo_c']),
            uv: _s(f['uv']),
            uvLabel: _s(f['uv_label']),
            windKmh: _n(f['wind_kmh']),
            windDir: _s(f['wind_dir']),
            note: _s(f['note']),
          ),
      ],
      trips: [
        for (final t in _maps(trips?['items']))
          (
            dayLabel: _s(t['day_label']),
            theme: _s(t['theme']),
            title: _s(t['title']),
            body: _s(t['body']),
            stops: [
              if (t['stops'] is List)
                for (final stop in t['stops'] as List)
                  if (stop is String) stop,
            ],
          ),
      ],
      tripsSub: _s(trips?['sub']),
      events: [
        for (final e in _maps(events?['items']))
          (
            dateLabel: _s(e['date_label']),
            weekLabel: _s(e['week_label']),
            title: _s(e['title']),
            badge: _s(e['badge']),
            next: e['next'] == true,
            meta: [
              for (final m in _maps(e['meta']))
                (
                  key: _s(m['k']),
                  value: _s(m['v']),
                  countdownTo: _s(m['countdown_to']).isEmpty
                      ? null
                      : _s(m['countdown_to']),
                ),
            ],
          ),
      ],
      eventsSub: _s(events?['sub']),
      eventsNote: _s(events?['note']),
      advice: [
        for (final a in _maps(payload['advice']))
          (title: _s(a['title']), text: _s(a['text'])),
      ],
      foot: _s(payload['foot']),
    );
  }
}
