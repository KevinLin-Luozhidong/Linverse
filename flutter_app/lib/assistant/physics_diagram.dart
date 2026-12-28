import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'physics_parser.dart';

class PhysicsDiagram extends StatelessWidget {
  const PhysicsDiagram(this.spec, {super.key});
  final PhysicsSpec spec;

  String get description {
    final data = spec.data;
    String quantity(Object? value, String unit) =>
        value == null ? '未给定' : '$value $unit';
    return switch (spec.type) {
      'wave' =>
        '向${data['direction'] == 'right' ? '右' : '左'}传播 · 振幅 ${quantity(data['amplitude'], data['displacementUnit'])} · 波长 ${quantity(data['wavelength'], data['positionUnit'])} · 初相 ${quantity(data['phase'], '°')}',
      'force' =>
        '倾角 ${data['inclineAngle']}° · 重力 ${quantity(data['gravity'], 'N')} · 支持力 ${quantity(data['normal'], 'N')} · ${data['friction'] == 'none' ? '无摩擦' : '摩擦力沿斜面向${data['friction'] == 'up' ? '上' : '下'} ${quantity(data['frictionMagnitude'], 'N')}'}',
      'ray' =>
        '平面镜 · 入射角 = 反射角${data['incidenceAngle'] == null ? '（角度未给定）' : ' = ${data['incidenceAngle']}°'}',
      _ => [
        '${data['layout'] == 'series' ? '串联' : '并联'} · 电源 ${quantity(data['voltage'], 'V')}',
        data['switchClosed'] ? '开关闭合' : '开关断开',
        if (data['ammeter']) '电流表',
        for (final (index, resistor) in (data['resistors'] as List).indexed)
          'R${index + 1} ${resistor['label']} ${quantity(resistor['resistance'], 'Ω')}',
      ].join(' · '),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Text('${spec.title}（示意图）', style: theme.textTheme.titleMedium),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: AspectRatio(
            aspectRatio: 1.5,
            child: CustomPaint(
              painter: _PhysicsPainter(spec, theme.colorScheme),
            ),
          ),
        ),
        Text(description),
      ],
    );
  }
}

class _PhysicsPainter extends CustomPainter {
  _PhysicsPainter(this.spec, this.colors);
  final PhysicsSpec spec;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 360, size.height / 240);
    final data = spec.data;
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = colors.onSurfaceVariant;
    final accent = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = colors.primary;
    void line(double left, double top, double right, double bottom) =>
        canvas.drawLine(Offset(left, top), Offset(right, bottom), ink);
    void arrow(Offset start, Offset end) {
      canvas.drawLine(start, end, accent);
      for (final turn in [-.45, .45]) {
        canvas.drawLine(
          end,
          end + Offset.fromDirection((start - end).direction + turn, 10),
          accent,
        );
      }
    }

    void label(String value, Offset center) {
      final text = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(color: colors.onSurface, fontSize: 15),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, center - text.size.center(Offset.zero));
      text.dispose();
    }

    double radians(num degrees) => degrees * math.pi / 180;
    switch (spec.type) {
      case 'wave':
        line(34, 36, 34, 196);
        line(20, 116, 340, 116);
        label('位移', const Offset(34, 19));
        label('位置', const Offset(335, 135));
        final phase = radians(data['phase'] ?? 0);
        final path = Path();
        for (var step = 0; step <= 288; step++) {
          final height = 116 - 60 * math.sin(phase + step * math.pi / 72);
          if (step == 0) {
            path.moveTo(34, height);
          } else {
            path.lineTo(34.0 + step, height);
          }
        }
        canvas.drawPath(path, accent);
        final crest = 34 + (math.pi / 2 - phase) % (2 * math.pi) * 72 / math.pi;
        line(crest, 56, crest, 116);
        arrow(Offset(crest, 202), Offset(crest + 144, 202));
        label('一个波长', Offset(crest + 72, 220));
        const left = Offset(225, 24), right = Offset(320, 24);
        data['direction'] == 'right' ? arrow(left, right) : arrow(right, left);
      case 'force':
        final angle = radians(data['inclineAngle']);
        final slope = Offset.fromDirection(-angle);
        final normal = Offset.fromDirection(-angle - math.pi / 2);
        const base = Offset(180, 133);
        final center = base + normal * 16;
        canvas.drawLine(base - slope * 106, base + slope * 106, ink);
        canvas.save();
        canvas.translate(center.dx, center.dy);
        canvas.rotate(-angle);
        canvas.drawRect(const Rect.fromLTWH(-24, -16, 48, 32), ink);
        canvas.restore();
        arrow(center, center + const Offset(0, 76));
        label('重力', center + const Offset(0, 94));
        arrow(center, center + normal * 76);
        label('支持力', center + normal * 99);
        if (data['friction'] != 'none') {
          final direction = data['friction'] == 'up' ? slope : -slope;
          arrow(center, center + direction * 76);
          label('摩擦力', center + direction * 105);
        }
      case 'ray':
        final angle = radians(data['incidenceAngle'] ?? 40);
        const center = Offset(180, 195);
        line(16, 195, 344, 195);
        for (double top = 30; top < 195; top += 10) {
          line(180, top, 180, top + 5);
        }
        label('法线', const Offset(180, 15));
        label('平面镜', const Offset(180, 216));
        label('入射光', const Offset(62, 30));
        label('反射光', const Offset(298, 30));
        final incoming = Offset.fromDirection(-math.pi / 2 - angle);
        final outgoing = Offset.fromDirection(-math.pi / 2 + angle);
        arrow(center + incoming * 150, center + incoming * 98);
        canvas.drawLine(center + incoming * 98, center, accent);
        arrow(center, center + outgoing * 66);
        canvas.drawLine(
          center + outgoing * 66,
          center + outgoing * 150,
          accent,
        );
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: 42),
          -math.pi / 2 - angle,
          angle * 2,
          false,
          ink,
        );
      case 'circuit':
        final count = (data['resistors'] as List).length;
        final parallel = data['layout'] == 'parallel';
        line(32, 42, 110, 42);
        line(110, 42, 154, data['switchClosed'] ? 42 : 16);
        canvas.drawCircle(const Offset(154, 42), 3, ink);
        if (data['ammeter']) {
          line(154, 42, 224, 42);
          canvas.drawCircle(const Offset(242, 42), 18, ink);
          label('A', const Offset(242, 42));
          line(260, 42, 328, 42);
        } else {
          line(154, 42, 328, 42);
        }
        line(32, 42, 32, 78);
        line(15, 78, 49, 78);
        line(23, 91, 41, 91);
        line(32, 91, 32, 208);
        line(328, 42, 328, 208);
        var previous = 32.0;
        for (var index = 0; index < count; index++) {
          final horizontal = parallel
              ? 180.0
              : 32 + 296 * (index + 1) / (count + 1);
          final vertical = parallel ? 208.0 - 46 * index : 208.0;
          final center = Offset(horizontal, vertical);
          line(previous, vertical, horizontal - 25, vertical);
          canvas.drawRect(
            Rect.fromCenter(center: center, width: 50, height: 24),
            accent,
          );
          label('R${index + 1}', center);
          if (parallel || index == count - 1) {
            line(horizontal + 25, vertical, 328, vertical);
          }
          if (!parallel) previous = horizontal + 25;
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PhysicsPainter oldDelegate) =>
      oldDelegate.spec != spec || oldDelegate.colors != colors;
}
