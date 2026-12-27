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
    curve: const Interval(0.48, 0.72, curve: Curves.easeOut),
  );
  late final Animation<double> _logoScale = Tween<double>(
    begin: 0.62,
    end: 1,
  ).animate(
    CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.48, 0.82, curve: Curves.easeOutBack),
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

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) {
      final progress = _controller.value;
      final barsOpacity = (1 - (progress / 0.66)).clamp(0.0, 1.0);
      final nameProgress = ((progress - 0.68) / 0.30).clamp(0.0, 1.0);
      final dismiss = progress >= 1;
      return IgnorePointer(
        ignoring: dismiss,
        child: AnimatedOpacity(
          opacity: dismiss ? 0 : 1,
          duration: const Duration(milliseconds: 420),
          child: ColoredBox(
            color: const Color(0xFF0E0E12),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 190,
                    height: 150,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Opacity(
                          opacity: barsOpacity,
                          child: CustomPaint(
                            size: const Size(190, 92),
                            painter: _PulseWavePainter(
                              progress: progress,
                              color: const Color(0xFFE3264F),
                            ),
                          ),
                        ),
                        Opacity(
                          opacity: _logoOpacity.value,
                          child: Transform.scale(
                            scale: _logoScale.value,
                            child: Image.asset(
                              'assets/pulse_logo.png',
                              width: 116,
                              height: 116,
                              fit: BoxFit.contain,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 42,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: List.generate('PULSE'.length, (index) {
                        final start = index * 0.13;
                        final reveal = ((nameProgress - start) / 0.42)
                            .clamp(0.0, 1.0);
                        return Opacity(
                          opacity: reveal,
                          child: Transform.translate(
                            offset: Offset(0, (1 - reveal) * 9),
                            child: Text(
                              'PULSE'[index],
                              style: const TextStyle(
                                color: Color(0xFFF5F5F7),
                                fontSize: 27,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 5,
                                decoration: TextDecoration.none,
                                decorationColor: Colors.transparent,
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _PulseWavePainter extends CustomPainter {
  const _PulseWavePainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final morph = Curves.easeInOutCubic.transform(
      ((progress - 0.34) / 0.32).clamp(0.0, 1.0),
    );

    // The logo contains three vertical waveform bars. Their final proportions
    // are matched here so the animated bars line up with the mark underneath.
    const finalBars = <({double x, double height, double width})>[
      (x: -12.3, height: 26.0, width: 11.3),
      (x: 1.3, height: 58.0, width: 15.9),
      (x: 12.3, height: 26.0, width: 11.3),
    ];

    final paint = Paint()
      ..color = color.withValues(alpha: 1 - morph * 0.18)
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
      oldDelegate.progress != progress || oldDelegate.color != color;
}
