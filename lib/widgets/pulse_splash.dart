import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A short, fully Flutter-rendered brand reveal shown once at app startup.
class PulseAnimatedSplash extends StatefulWidget {
  const PulseAnimatedSplash({super.key});

  @override
  State<PulseAnimatedSplash> createState() => _PulseAnimatedSplashState();
}

class _PulseAnimatedSplashState extends State<PulseAnimatedSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3900),
  )..forward();

  late final Animation<double> _logoOpacity = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.42, 0.66, curve: Curves.easeOut),
  );
  late final Animation<double> _logoScale = Tween<double>(
    begin: 0.62,
    end: 1,
  ).animate(
    CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.42, 0.70, curve: Curves.easeOutBack),
    ),
  );

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (mounted) setState(() {});
        });
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  late final Animation<double> _fadeOut = Tween<double>(
    begin: 1,
    end: 0,
  ).animate(
    CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.94, 1, curve: Curves.easeOut),
    ),
  );

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _fadeOut,
    child: IgnorePointer(
      ignoring: _controller.value >= 1,
      child: ColoredBox(
        color: const Color(0xFF0E0E12),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 190,
                height: 122,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CustomPaint(
                      size: const Size(190, 92),
                      painter: _PulseWavePainter(
                        controller: _controller,
                        color: const Color(0xFFE3264F),
                      ),
                    ),
                    AnimatedBuilder(
                      animation: _controller,
                      child: Image.asset(
                        'assets/pulse_logo.png',
                        width: 116,
                        height: 116,
                        fit: BoxFit.contain,
                      ),
                      builder: (context, child) => Opacity(
                        opacity: _logoOpacity.value,
                        child: Transform.scale(
                          scale: _logoScale.value,
                          child: child,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Transform.translate(
                offset: const Offset(0, -28),
                child: SizedBox(
                  height: 38,
                  child: AnimatedBuilder(
                    animation: _controller,
                    builder: (context, _) {
                      final nameProgress =
                          ((_controller.value - 0.60) / 0.34).clamp(0.0, 1.0);
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate('PULSE'.length, (index) {
                          final start = index * 0.10;
                          final reveal = ((nameProgress - start) / 0.40)
                              .clamp(0.0, 1.0);
                          return Opacity(
                            opacity: reveal,
                            child: Transform.translate(
                              offset: Offset(0, (1 - reveal) * 7),
                              child: Text(
                                'PULSE'[index],
                                style: const TextStyle(
                                  color: Color(0xFFF5F5F7),
                                  fontFamily: 'sans-serif-black',
                                  fontSize: 26,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 4.4,
                                  decoration: TextDecoration.none,
                                ),
                              ),
                            ),
                          );
                        }),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _PulseWavePainter extends CustomPainter {
  const _PulseWavePainter({
    required this.controller,
    required this.color,
  }) : super(repaint: controller);

  final Animation<double> controller;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final progress = controller.value;
    final morph = Curves.easeInOutCubic.transform(
      ((progress - 0.30) / 0.32).clamp(0.0, 1.0),
    );
    final barsOpacity = (1 - (progress / 0.62)).clamp(0.0, 1.0);
    if (barsOpacity <= 0) return;

    const finalBars = <({double x, double height, double width})>[
      (x: -12.3, height: 26.0, width: 11.3),
      (x: 1.3, height: 58.0, width: 15.9),
      (x: 12.3, height: 26.0, width: 11.3),
    ];

    final paint = Paint()
      ..color = color.withValues(alpha: barsOpacity * (1 - morph * 0.18))
      ..strokeCap = StrokeCap.round;

    final centerX = size.width / 2;
    final centerY = size.height / 2;
    final phase = progress * math.pi * 8;
    final scale = size.height / 116.0;

    for (var i = 0; i < finalBars.length; i++) {
      final bar = finalBars[i];
      final wave = (math.sin(i * 1.35 - phase) * 0.5 + 0.5);
      final animatedHeight = 12 + wave * 66;
      final height = animatedHeight * (1 - morph) + bar.height * morph;
      final animatedX = (i - 1) * 25.0;
      final x = (animatedX * (1 - morph) + bar.x * morph) * scale;
      final width = (5.2 * (1 - morph) + bar.width * morph) * scale;

      paint.strokeWidth = width;
      canvas.drawLine(
        Offset(centerX + x, centerY - height * scale / 2),
        Offset(centerX + x, centerY + height * scale / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PulseWavePainter oldDelegate) =>
      oldDelegate.controller != controller || oldDelegate.color != color;
}