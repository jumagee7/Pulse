import 'dart:async';

import 'package:flutter/material.dart';

import '../services/download_store.dart';

/// iOS Dynamic-Island-style pill that slides down from the top of the screen
/// while downloads are in flight, then collapses into a brief "done" state.
class DownloadHud extends StatefulWidget {
  const DownloadHud({super.key, required this.store});

  final DownloadStore store;

  @override
  State<DownloadHud> createState() => _DownloadHudState();
}

class _DownloadHudState extends State<DownloadHud>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    reverseDuration: const Duration(milliseconds: 260),
  );
  Timer? _hideTimer;
  List<({String title, double progress})> _items = const [];
  List<String> _completed = const [];

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(DownloadHud oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_sync);
      widget.store.addListener(_sync);
      _sync();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    widget.store.removeListener(_sync);
    _controller.dispose();
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    final titles = widget.store.activeDownloadTitles;
    if (titles.isNotEmpty) {
      _hideTimer?.cancel();
      final items = [
        for (final entry in titles.entries)
          (
            title: entry.value,
            progress: widget.store.progressFor(entry.key) ?? 0,
          ),
      ];
      setState(() {
        _items = items;
        _completed = const [];
      });
      _controller.forward();
    } else if (_items.isNotEmpty) {
      // Everything finished (or failed) — flash a done state, then retract.
      final done = [for (final item in _items) item.title];
      setState(() {
        _items = const [];
        _completed = done;
      });
      _hideTimer?.cancel();
      _hideTimer = Timer(const Duration(milliseconds: 2000), () {
        if (mounted) setState(() => _completed = const []);
        _controller.reverse();
      });
    } else if (_completed.isEmpty) {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.only(top: topPadding + 8),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            final hidden =
                _items.isEmpty && _completed.isEmpty ||
                _controller.value == 0;
            if (hidden) return const SizedBox.shrink();
            return IgnorePointer(
              child: Opacity(
                opacity: _controller.value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, -14 * (1 - _controller.value)),
                  child: child,
                ),
              ),
            );
          },
          child: AnimatedSize(
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic,
            child: _pill(),
          ),
        ),
      ),
    );
  }

  Widget _pill() {
    if (_items.isEmpty && _completed.isEmpty) {
      return const SizedBox.shrink();
    }
    final isDone = _items.isEmpty;
    final progress = _items.isEmpty
        ? 1.0
        : _items.map((item) => item.progress).reduce((a, b) => a + b) /
              _items.length;
    final label = isDone
        ? (_completed.length == 1
              ? 'Downloaded: ${_ellipsize(_completed.first)}'
              : '${_completed.length} downloads complete')
        : (_items.length == 1
              ? _ellipsize(_items.first.title)
              : '${_items.length} downloads');
    return Container(
      constraints: const BoxConstraints(maxWidth: 340),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xF20B0B10),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        boxShadow: const [
          BoxShadow(
            color: Colors.black45,
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isDone ? Icons.check_circle_rounded : Icons.downloading_rounded,
                size: 16,
                color: isDone ? const Color(0xFF30D158) : Colors.white70,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!isDone) ...[
                const SizedBox(width: 10),
                Text(
                  '${(progress * 100).round()}%',
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 3,
              backgroundColor: Colors.white.withValues(alpha: 0.14),
              valueColor: AlwaysStoppedAnimation<Color>(
                isDone ? const Color(0xFF30D158) : Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _ellipsize(String text) =>
      text.length > 42 ? '${text.substring(0, 42)}…' : text;
}
