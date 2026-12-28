import 'package:flutter/material.dart';

import 'repository.dart';

enum _Metric {
  temperature('温度'),
  ultraviolet('紫外线'),
  wind('风力');

  const _Metric(this.label);
  final String label;
}

class ShantouView extends StatefulWidget {
  const ShantouView(this.board, {super.key});
  final ShantouBoard board;

  @override
  State<ShantouView> createState() => _ShantouViewState();
}

class _ShantouViewState extends State<ShantouView> {
  _Metric metric = _Metric.temperature;

  String _meta(EventMeta meta) {
    final target = DateTime.tryParse(meta.countdownTo ?? '');
    if (target == null) return meta.value;
    final now = DateTime.now();
    final days = DateTime.utc(
      target.year,
      target.month,
      target.day,
    ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    return days > 0
        ? '距开幕 $days 天'
        : days == 0
        ? '就是今天'
        : '已开幕';
  }

  Widget _card(String title, List<Widget> details, {bool accent = false}) {
    final theme = Theme.of(context);
    return Card(
      color: accent ? theme.colorScheme.secondaryContainer : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            ...details,
          ],
        ),
      ),
    );
  }

  Widget _heading(String title, [String sub = '']) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        if (sub.isNotEmpty) Text(sub),
      ],
    ),
  );

  Widget _grid(List<Widget> cards) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = (constraints.maxWidth / 196).floor().clamp(1, 4);
      return Wrap(
        children: [
          for (final card in cards)
            SizedBox(width: constraints.maxWidth / columns, child: card),
        ],
      );
    },
  );

  Widget _forecast(Forecast day) =>
      _card('${day.today ? '今天 · ' : ''}${day.weekday} ${day.dateLabel}', [
        Icon(switch (day.icon) {
          'sun' => Icons.wb_sunny_outlined,
          'mix' => Icons.wb_cloudy_outlined,
          _ => Icons.cloud_outlined,
        }),
        Text(day.condition),
        Text(switch (metric) {
          _Metric.temperature => '${day.hiC}° / ${day.loC}°',
          _Metric.ultraviolet => '${day.uv} ${day.uvLabel}',
          _Metric.wind => '${day.windKmh} km/h ${day.windDir}',
        }, style: Theme.of(context).textTheme.titleMedium),
        if (day.note.isNotEmpty) Text(day.note),
      ], accent: day.today);

  Widget _bar(num value) =>
      LinearProgressIndicator(value: value.clamp(0, 100) / 100);

  @override
  Widget build(BuildContext context) {
    final board = widget.board;
    final hero = board.hero;
    final sun = board.sun;
    return ListView(
      key: const PageStorageKey('shantou'),
      padding: const EdgeInsets.all(12),
      children: [
        _card(hero?.place ?? '汕头', [
          Text('${board.date} ${board.weekday}'.trim()),
          if (hero != null) ...[
            Text(
              '${hero.condition} ${hero.tempC}°C',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            if (hero.sub.isNotEmpty) Text(hero.sub),
          ],
        ], accent: true),
        if (sun != null)
          _card('太阳轨迹', [
            Text('日出 ${sun.sunrise} · 日落 ${sun.sunset}'),
            if (sun.daylight.isNotEmpty) Text('日光时长 ${sun.daylight}'),
            if (sun.nightLowC != null) Text('夜间最低 ${sun.nightLowC}°C'),
          ]),
        if (board.tiles.isNotEmpty) ...[
          _heading('今日气象指标'),
          _grid([
            for (final tile in board.tiles)
              _card(tile.label, [
                Text('${tile.value}${tile.unit} ${tile.badge}'.trim()),
                if (tile.compassDeg != null) Text('风向 ${tile.compassDeg}°'),
                if ((tile.bar ?? tile.markerPct) case final num value)
                  _bar(value),
                if (tile.note.isNotEmpty) Text(tile.note),
              ]),
          ]),
        ],
        if (board.life.isNotEmpty) ...[
          _heading('生活指数', board.lifeSub),
          _grid([
            for (final item in board.life)
              _card('${item.name} · ${item.level}', [
                if (item.bar case final num value) _bar(value),
                Text(item.text),
              ], accent: item.hot),
          ]),
        ],
        if (board.forecast.isNotEmpty) ...[
          _heading('四日预报'),
          Wrap(
            spacing: 6,
            children: [
              for (final option in _Metric.values)
                ChoiceChip(
                  showCheckmark: false,
                  label: Text(option.label),
                  selected: metric == option,
                  onSelected: (_) => setState(() => metric = option),
                ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final day in board.forecast)
                  SizedBox(width: 188, child: _forecast(day)),
              ],
            ),
          ),
        ],
        if (board.trips.isNotEmpty) ...[
          _heading('周末两日游', board.tripsSub),
          for (final trip in board.trips)
            _card(trip.title, [
              Text('${trip.dayLabel} · ${trip.theme}'),
              Text(trip.body),
              Wrap(
                spacing: 6,
                children: [
                  for (final stop in trip.stops) Chip(label: Text(stop)),
                ],
              ),
            ]),
        ],
        if (board.events.isNotEmpty) ...[
          _heading('展会时间线', board.eventsSub),
          for (final event in board.events)
            _card(event.title, [
              Text(
                '${event.dateLabel} ${event.weekLabel} ${event.badge}'.trim(),
              ),
              for (final meta in event.meta) Text('${meta.key}：${_meta(meta)}'),
            ], accent: event.next),
          if (board.eventsNote.isNotEmpty) Text(board.eventsNote),
        ],
        if (board.advice.isNotEmpty) ...[
          _heading('出行建议'),
          for (final advice in board.advice)
            _card(advice.title, [Text(advice.text)]),
        ],
        if (board.foot.isNotEmpty) Text(board.foot),
      ],
    );
  }
}
