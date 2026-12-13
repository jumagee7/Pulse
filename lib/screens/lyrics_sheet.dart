import 'package:flutter/material.dart';

import '../services/lyrics_service.dart';
import '../widgets/pulse_widgets.dart';

class LyricsSheet extends StatefulWidget {
  const LyricsSheet({
    super.key,
    required this.title,
    required this.artist,
    required this.duration,
    required this.positionStream,
    required this.service,
    this.album,
  });

  final String title;
  final String artist;
  final String? album;
  final Duration duration;
  final Stream<Duration> positionStream;
  final LyricsService service;

  @override
  State<LyricsSheet> createState() => _LyricsSheetState();
}

class _LyricsSheetState extends State<LyricsSheet> {
  final _scrollController = ScrollController();
  TrackLyrics? _lyrics;
  String? _error;
  bool _loading = true;
  int _lastScrolledIndex = -1;

  @override
  void initState() {
    super.initState();
    _loadLyrics();
  }

  Future<void> _loadLyrics() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final lyrics = await widget.service.fetch(
        title: widget.title,
        artist: widget.artist,
        album: widget.album,
        duration: widget.duration,
      );
      if (!mounted) return;
      setState(() {
        _lyrics = lyrics;
        _loading = false;
        _error = null;
      });
    } on LyricsRateLimitException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.retryAfter == null
            ? 'Lyrics are temporarily rate-limited. Try again later.'
            : 'Lyrics are temporarily rate-limited. Try again in ${error.retryAfter!.inSeconds} seconds.';
      });
    } on LyricsException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  int _activeLineIndex(List<LyricLine> lines, Duration position) {
    var activeIndex = -1;
    for (var index = 0; index < lines.length; index++) {
      final start = lines[index].start;
      if (start == null || start > position) break;
      activeIndex = index;
    }
    return activeIndex;
  }

  void _scrollToLine(int index) {
    if (index < 0 || index == _lastScrolledIndex) return;
    _lastScrolledIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      final offset = (index * 62.0 - position.viewportDimension / 2 + 31).clamp(
        0.0,
        position.maxScrollExtent,
      );
      _scrollController.animateTo(
        offset,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: pulseMuted.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Icon(Icons.lyrics_rounded, color: pulseRed),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: pulseText,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      widget.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: pulseMuted, fontSize: 13),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close lyrics',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, color: pulseMuted),
              ),
            ],
          ),
          Divider(color: pulseRaised, height: 22),
          Expanded(child: _buildLyrics()),
        ],
      ),
    ),
  );

  Widget _buildLyrics() {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: pulseRed));
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: pulseMuted, height: 1.5),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _loadLyrics,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    final lyrics = _lyrics;
    if (lyrics == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No lyrics were found for this track.',
            textAlign: TextAlign.center,
            style: TextStyle(color: pulseMuted, height: 1.5),
          ),
        ),
      );
    }
    if (lyrics.instrumental) {
      return const Center(
        child: Text(
          'This track is marked as instrumental.',
          style: TextStyle(color: pulseMuted),
        ),
      );
    }
    if (lyrics.lines.isEmpty) {
      return const Center(
        child: Text(
          'No lyrics are available.',
          style: TextStyle(color: pulseMuted),
        ),
      );
    }

    return Column(
      children: [
        Expanded(
          child: lyrics.isSynced
              ? StreamBuilder<Duration>(
                  stream: widget.positionStream,
                  builder: (context, snapshot) {
                    final activeIndex = _activeLineIndex(
                      lyrics.lines,
                      snapshot.data ?? Duration.zero,
                    );
                    _scrollToLine(activeIndex);
                    return ListView.builder(
                      controller: _scrollController,
                      itemExtent: 62,
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      itemCount: lyrics.lines.length,
                      itemBuilder: (context, index) => Center(
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 180),
                          style: TextStyle(
                            color: index == activeIndex
                                ? Theme.of(context).colorScheme.primary
                                : pulseMuted.withValues(alpha: 0.7),
                            fontSize: index == activeIndex ? 19 : 16,
                            fontWeight: index == activeIndex
                                ? FontWeight.w700
                                : FontWeight.w500,
                            height: 1.3,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Text(
                              lyrics.lines[index].text,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                )
              : ListView(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 32),
                  children: [
                    for (final line in lyrics.lines)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        child: Text(
                          line.text,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: pulseText,
                            fontSize: 17,
                            height: 1.45,
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Text(
            '${lyrics.isSynced ? 'Synced lyrics' : 'Lyrics'} · ${lyrics.source}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: pulseMuted, fontSize: 11),
          ),
        ),
      ],
    );
  }
}
