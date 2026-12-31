import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import '../models/track.dart';
import '../services/download_store.dart';
import '../services/media_catalog.dart';
import '../services/music_handler.dart';

const pulseGreyBackground = Color(0xFF131317);
const pulseBlackBackground = Color(0xFF000000);
const pulseGreySurface = Color(0xFF1B1B1F);
const pulseGreyRaised = Color(0xFF29282D);
const pulseGreyCard = Color(0xFF1F1F23);
const pulseBlackSurface = Color(0xFF111115);
const pulseBlackRaised = Color(0xFF1B1B20);
const pulseBlackCard = Color(0xFF141419);
const pulseText = Color(0xFFE4E1E7);
const pulseMuted = Color(0xFFBDB8C0);

const pulseThemeColorNames = <String>[
  'Teal',
  'Cobalt Blue',
  'Amber Gold',
  'Emerald',
  'Hot Pink',
  'Coral Red',
  'Cyan',
  'Tangerine',
  'Sky Blue',
  'Crimson',
  'Lime Pulse',
  'Mint',
  'Indigo',
  'Electric Violet',
  'Magenta',
  'Rose Quartz',
  'Terracotta',
  'Bronze',
  'Slate Steel',
  'Champagne / Sand',
  'Purple',
  'Pink',
];

const pulseThemeColors = <Color>[
  Color(0xFF14B8A6),
  Color(0xFF3B82F6),
  Color(0xFFF59E0B),
  Color(0xFF10B981),
  Color(0xFFEC4899),
  Color(0xFFF43F5E),
  Color(0xFF06B6D4),
  Color(0xFFF97316),
  Color(0xFF0EA5E9),
  Color(0xFFDC2626),
  Color(0xFF84CC16),
  Color(0xFF34D399),
  Color(0xFF6366F1),
  Color(0xFF8B5CF6),
  Color(0xFFD946EF),
  Color(0xFFFB7185),
  Color(0xFFC2410C),
  Color(0xFFA16207),
  Color(0xFF64748B),
  Color(0xFFD6B88C),
  Color(0xFFA855F7),
  Color(0xFFEC4899),
];

class PulseThemePalette extends ChangeNotifier {
  int accentIndex = 9;
  bool blackBackground = true;

  Color get accent => pulseThemeColors[accentIndex];
  Color get background =>
      blackBackground ? pulseBlackBackground : pulseGreyBackground;
  Color get surface => blackBackground ? pulseBlackSurface : pulseGreySurface;
  Color get raised => blackBackground ? pulseBlackRaised : pulseGreyRaised;
  Color get card => blackBackground ? pulseBlackCard : pulseGreyCard;
  Color get seekTrack =>
      blackBackground ? const Color(0xFF27272C) : const Color(0xFF353439);

  void update({required int accentIndex, required bool blackBackground}) {
    if (accentIndex < 0 || accentIndex >= pulseThemeColors.length) {
      throw ArgumentError.value(accentIndex, 'accentIndex');
    }
    if (this.accentIndex == accentIndex &&
        this.blackBackground == blackBackground) {
      return;
    }
    this.accentIndex = accentIndex;
    this.blackBackground = blackBackground;
    notifyListeners();
  }
}

final pulseThemePalette = PulseThemePalette();
Color get pulseRed => pulseThemePalette.accent;
Color get pulseBackground => pulseThemePalette.background;
Color get pulseSurface => pulseThemePalette.surface;
Color get pulseRaised => pulseThemePalette.raised;
Color get pulseCard => pulseThemePalette.card;
Color get pulseSeekTrack => pulseThemePalette.seekTrack;

ThemeData pulseTheme() => ThemeData(
  brightness: Brightness.dark,
  scaffoldBackgroundColor: pulseBackground,
  colorScheme: ColorScheme.dark(
    primary: pulseRed,
    secondary: pulseRed,
    surface: pulseSurface,
    error: pulseRed,
  ),
  fontFamily: 'Roboto',
  bottomSheetTheme: BottomSheetThemeData(
    backgroundColor: pulseSurface,
    modalBackgroundColor: pulseSurface,
    shape: RoundedRectangleBorder(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      side: BorderSide(color: Colors.white.withValues(alpha: 0.14), width: 1),
    ),
  ),
  appBarTheme: AppBarTheme(
    backgroundColor: pulseBackground,
    foregroundColor: pulseText,
    elevation: 0,
  ),
  snackBarTheme: SnackBarThemeData(
    backgroundColor: pulseRaised,
    contentTextStyle: const TextStyle(color: pulseText),
    behavior: SnackBarBehavior.floating,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  ),
  sliderTheme: SliderThemeData(
    activeTrackColor: pulseRed,
    inactiveTrackColor: pulseRaised,
    thumbColor: pulseText,
    overlayColor: pulseRed.withValues(alpha: 0.2),
    trackHeight: 3,
  ),
  useMaterial3: true,
);

class PulsePageHeader extends StatelessWidget {
  const PulsePageHeader({
    super.key,
    required this.title,
    required this.leading,
    required this.trailing,
    this.titleWidget,
  });

  final String title;
  final Widget leading;
  final Widget trailing;
  final Widget? titleWidget;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: SizedBox(
      height: 52,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Align(alignment: Alignment.centerLeft, child: leading),
          Center(
            child:
                titleWidget ??
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: pulseText,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
          ),
          Align(alignment: Alignment.centerRight, child: trailing),
        ],
      ),
    ),
  );
}

class PulseBottomNavigation extends StatelessWidget {
  const PulseBottomNavigation({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  static const _destinations =
      <({IconData icon, IconData selectedIcon, String label})>[
        (
          icon: Icons.home_outlined,
          selectedIcon: Icons.home_rounded,
          label: 'Home',
        ),
        (
          icon: Icons.library_music_outlined,
          selectedIcon: Icons.library_music_rounded,
          label: 'Library',
        ),
        (
          icon: Icons.explore_outlined,
          selectedIcon: Icons.explore_rounded,
          label: 'Discover',
        ),
        (
          icon: Icons.favorite_border_rounded,
          selectedIcon: Icons.favorite_rounded,
          label: 'Liked',
        ),
        (
          icon: Icons.video_library_outlined,
          selectedIcon: Icons.video_library_rounded,
          label: 'Videos',
        ),
      ];

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) => Material(
    color: pulseBackground,
    child: SafeArea(
      top: false,
      child: SizedBox(
        height: 68,
        child: Row(
          children: [
            for (var index = 0; index < _destinations.length; index++)
              Expanded(
                child: _BottomNavigationItem(
                  destination: _destinations[index],
                  selected: selectedIndex == index,
                  onTap: () => onDestinationSelected(index),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

class _BottomNavigationItem extends StatelessWidget {
  const _BottomNavigationItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final ({IconData icon, IconData selectedIcon, String label}) destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: destination.label,
    child: InkWell(
      onTap: onTap,
      child: Align(
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 48,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? pulseRed.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(
                selected ? destination.selectedIcon : destination.icon,
                color: selected ? pulseRed : pulseMuted,
                size: 24,
              ),
            ),
            const SizedBox(height: 2),
            ExcludeSemantics(
              child: Opacity(
                opacity: selected ? 1 : 0,
                child: Text(
                  destination.label,
                  style: TextStyle(
                    color: pulseRed,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class PulseLogo extends StatelessWidget {
  const PulseLogo({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.25),
      child: Image.asset(
        'assets/pulse_monochrome.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        color: accent,
        colorBlendMode: BlendMode.srcIn,
      ),
    );
  }
}

class PulseArtwork extends StatelessWidget {
  const PulseArtwork({
    super.key,
    this.size = 54,
    this.seed = 0,
    this.artworkUri,
    this.mediaUri,
    this.borderRadius,
    this.preferExactArtwork = false,
  });

  final double size;
  final int seed;
  final String? artworkUri;
  final String? mediaUri;
  final double? borderRadius;
  final bool preferExactArtwork;

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? size * 0.19;
    final accent = Theme.of(context).colorScheme.primary;
    // Keep missing/failed artwork visually consistent with the active theme:
    // the monochrome mark is tinted at render time, not baked into the asset.
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: pulseSurface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      alignment: Alignment.center,
      padding: EdgeInsets.all(size * 0.19),
      child: Image.asset(
        'assets/pulse_monochrome.png',
        width: size * 0.62,
        height: size * 0.62,
        fit: BoxFit.contain,
        color: accent,
        colorBlendMode: BlendMode.srcIn,
      ),
    );
    if (artworkUri != null && artworkUri!.startsWith('file://')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.file(
          File(Uri.parse(artworkUri!).toFilePath()),
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: (size * 2).round(),
          errorBuilder: (context, error, stackTrace) => fallback,
        ),
      );
    }
    if (artworkUri != null &&
        (artworkUri!.startsWith('http://') ||
            artworkUri!.startsWith('https://'))) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.network(
          artworkUri!,
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: (size * 2).round(),
          loadingBuilder: (context, child, progress) =>
              progress == null ? child : fallback,
          errorBuilder: (context, error, stackTrace) => fallback,
        ),
      );
    }
    if (artworkUri == null && mediaUri == null) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: FutureBuilder<Uint8List?>(
        future: MediaCatalog().loadArtwork(
          artworkUri,
          mediaUri: mediaUri,
          preferExactArtwork: preferExactArtwork,
        ),
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes == null || bytes.isEmpty) return fallback;
          return Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: (size * 2).round(),
            errorBuilder: (context, error, stackTrace) => fallback,
          );
        },
      ),
    );
  }
}

class PulseSectionTitle extends StatelessWidget {
  const PulseSectionTitle({
    super.key,
    required this.title,
    this.trailing,
    this.onTrailing,
  });

  final String title;
  final String? trailing;
  final VoidCallback? onTrailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              color: pulseText,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
        ),
        if (trailing != null)
          TextButton(
            onPressed: onTrailing,
            child: Text(
              trailing!,
              style: TextStyle(color: pulseRed, fontSize: 13),
            ),
          ),
      ],
    ),
  );
}

/// Small indicator shown next to a track row: a progress ring while a
/// YouTube track downloads, a check once it is stored locally. Renders
/// nothing for non-YouTube tracks or when no [DownloadStore] is provided.
class PulseDownloadBadge extends StatelessWidget {
  const PulseDownloadBadge({
    super.key,
    required this.videoId,
    required this.store,
  });

  final String? videoId;
  final DownloadStore store;

  @override
  Widget build(BuildContext context) {
    final id = videoId;
    if (id == null) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        if (store.isDownloading(id)) {
          return SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              value: store.progressFor(id),
              strokeWidth: 2,
              color: pulseRed,
            ),
          );
        }
        if (store.isDownloaded(id)) {
          return const Tooltip(
            message: 'Downloaded',
            child: Icon(
              Icons.download_done_rounded,
              color: pulseMuted,
              size: 18,
            ),
          );
        }
        return const SizedBox.shrink();
      },
    );
  }
}

class PulseTrackTile extends StatelessWidget {
  const PulseTrackTile({
    super.key,
    required this.track,
    required this.index,
    required this.isPlaying,
    required this.onTap,
    required this.onMore,
    this.downloads,
  });

  final Track track;
  final int index;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback onMore;
  final DownloadStore? downloads;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(15),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 5),
          child: Row(
            children: [
              Stack(
                children: [
                  PulseArtwork(
                    size: 52,
                    seed: track.id.hashCode,
                    artworkUri: track.displayArtworkUri,
                    mediaUri: track.path,
                    preferExactArtwork: false,
                  ),
                  if (isPlaying)
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: Container(
                        width: 23,
                        height: 20,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        alignment: Alignment.center,
                        child: const PulsePlayingIndicator(size: 12),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isPlaying ? pulseRed : pulseText,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: pulseMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              if (downloads != null)
                PulseDownloadBadge(videoId: track.videoId, store: downloads!),
              IconButton(
                onPressed: onMore,
                tooltip: 'More options',
                icon: const Icon(Icons.more_vert, color: pulseMuted),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class PulsePlayingIndicator extends StatefulWidget {
  const PulsePlayingIndicator({super.key, this.size = 14, this.color, this.animate = true});

  final double size;
  final Color? color;
  final bool animate;

  @override
  State<PulsePlayingIndicator> createState() => _PulsePlayingIndicatorState();
}

class _PulsePlayingIndicatorState extends State<PulsePlayingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 720),
    );
    if (widget.animate) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant PulsePlayingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate && !oldWidget.animate) {
      _controller.repeat();
    } else if (!widget.animate && oldWidget.animate) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: widget.size,
    height: widget.size,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (var index = 0; index < 3; index++)
          AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final phase = (_controller.value + index / 3) % 1;
              final height = widget.size * (widget.animate
                  ? 0.25 + (math.sin(phase * math.pi * 2) + 1) * 0.3
                  : 0.55);
              return Container(
                width: widget.size / 5,
                height: height,
                decoration: BoxDecoration(
                  color: widget.color ?? pulseRed,
                  borderRadius: BorderRadius.circular(2),
                ),
              );
            },
          ),
      ],
    ),
  );
}

class PulseMiniPlayer extends StatefulWidget {
  const PulseMiniPlayer({
    super.key,
    required this.handler,
    required this.onOpen,
    required this.isFavorite,
    required this.onFavorite,
  });

  final PulseAudioHandler handler;
  final VoidCallback onOpen;
  final bool Function(String id) isFavorite;
  final ValueChanged<String> onFavorite;

  @override
  State<PulseMiniPlayer> createState() => _PulseMiniPlayerState();
}

class _PulseMiniPlayerState extends State<PulseMiniPlayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animController;
  Animation<double>? _offsetAnimation;
  double _dragX = 0;
  int _animGeneration = 0;

  PulseAudioHandler get handler => widget.handler;
  VoidCallback get onOpen => widget.onOpen;
  bool Function(String id) get isFavorite => widget.isFavorite;
  ValueChanged<String> get onFavorite => widget.onFavorite;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(vsync: this);
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  double get _visualOffset => _offsetAnimation?.value ?? _dragX;

  void _animateOffset(
    double from,
    double to,
    Duration duration, [
    VoidCallback? onDone,
  ]) {
    final generation = ++_animGeneration;
    _offsetAnimation = Tween<double>(begin: from, end: to).animate(
      CurvedAnimation(parent: _animController, curve: Curves.easeOutCubic),
    );
    _animController.duration = duration;
    _animController.forward(from: 0).then((_) {
      if (!mounted || generation != _animGeneration) return;
      setState(() => _dragX = to);
      onDone?.call();
    });
  }

  void _onDragStart(DragStartDetails _) {
    final current = _visualOffset;
    _animGeneration++;
    _animController.stop();
    setState(() {
      _dragX = current;
      _offsetAnimation = null;
    });
  }

  void _onDragUpdate(DragUpdateDetails details) {
    setState(() => _dragX += details.delta.dx);
  }

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final width = MediaQuery.sizeOf(context).width;
    final distance = width * 1.3;
    final shouldChange = _dragX.abs() > 48 || velocity.abs() > 450;
    if (!shouldChange) {
      _animateOffset(_dragX, 0, const Duration(milliseconds: 220));
      return;
    }
    final sign = velocity.abs() > 800
        ? velocity.sign
        : (_dragX == 0 ? velocity.sign : _dragX.sign);
    if (sign == 0) {
      _animateOffset(_dragX, 0, const Duration(milliseconds: 220));
      return;
    }
    final target = sign * distance;
    _animateOffset(_dragX, target, const Duration(milliseconds: 190), () {
      if (!mounted) return;
      if (sign < 0) {
        widget.handler.skipToNext();
      } else {
        widget.handler.skipToPrevious();
      }
      _animateOffset(target, 0, const Duration(milliseconds: 320));
    });
  }

  void _onDragCancel() {
    _animateOffset(_dragX, 0, const Duration(milliseconds: 200));
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: _onDragCancel,
      child: _buildBar(context),
    );
  }

  Widget _buildBar(BuildContext context) => StreamBuilder<MediaItem?>(
    stream: handler.mediaItem,
    builder: (context, snapshot) {
      final item = snapshot.data;
      if (item == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 512),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.28),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          pulseRed.withValues(alpha: 0.16),
                          pulseSurface.withValues(alpha: 0.48),
                          pulseBackground.withValues(alpha: 0.56),
                        ],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.2),
                        width: 1.2,
                      ),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: StreamBuilder<PlaybackState>(
                        stream: handler.playbackState,
                        builder: (context, stateSnapshot) {
                          final playing = stateSnapshot.data?.playing ?? false;
                          final duration =
                              item.duration ??
                              handler.player.duration ??
                              Duration.zero;
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: AnimatedBuilder(
                                      animation: _animController,
                                      builder: (context, child) {
                                        final offset = _visualOffset;
                                        final fade =
                                            (offset.abs() /
                                                    (MediaQuery.sizeOf(context)
                                                            .width *
                                                        0.5))
                                                .clamp(0.0, 0.45);
                                        return Opacity(
                                          opacity: 1 - fade,
                                          child: Transform.translate(
                                            offset: Offset(offset, 0),
                                            child: child,
                                          ),
                                        );
                                      },
                                      child: InkWell(
                                        onTap: onOpen,
                                        child: Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            12,
                                            8,
                                            6,
                                            8,
                                          ),
                                          child: Row(
                                            children: [
                                              PulseArtwork(
                                                size: 44,
                                                seed: item.id.hashCode,
                                                artworkUri: item.artUri
                                                    ?.toString(),
                                                mediaUri:
                                                    item.extras?['path']
                                                        as String?,
                                                borderRadius: 8,
                                                preferExactArtwork: false,
                                              ),
                                              const SizedBox(width: 11),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Row(
                                                      children: [
                                                        Flexible(
                                                          child: PulseMarqueeText(
                                                            text: item.title,
                                                            style:
                                                                const TextStyle(
                                                                  fontSize: 13,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                  color:
                                                                      pulseText,
                                                                ),
                                                          ),
                                                        ),
                                                        if (playing) ...[
                                                          const SizedBox(
                                                            width: 6,
                                                          ),
                                                          const PulsePlayingIndicator(),
                                                        ],
                                                      ],
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      item.artist ??
                                                          'Unknown artist',
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: const TextStyle(
                                                        fontSize: 11,
                                                        color: pulseMuted,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: isFavorite(item.id)
                                        ? 'Remove from Liked Songs'
                                        : 'Like song',
                                    onPressed: () => onFavorite(item.id),
                                    style: IconButton.styleFrom(
                                      fixedSize: const Size(44, 44),
                                      padding: EdgeInsets.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    icon: Icon(
                                      isFavorite(item.id)
                                          ? Icons.favorite
                                          : Icons.favorite_border,
                                      color: isFavorite(item.id)
                                          ? pulseRed
                                          : pulseMuted,
                                      size: 21,
                                    ),
                                  ),
                                  Tooltip(
                                    message: playing ? 'Pause' : 'Play',
                                    child: SizedBox(
                                      width: 44,
                                      height: 44,
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(14),
                                        child: BackdropFilter(
                                          filter: ImageFilter.blur(
                                            sigmaX: 12,
                                            sigmaY: 12,
                                          ),
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              gradient: LinearGradient(
                                                begin: Alignment.topLeft,
                                                end: Alignment.bottomRight,
                                                colors: [
                                                  pulseRed.withValues(
                                                    alpha: 0.45,
                                                  ),
                                                  pulseRed.withValues(
                                                    alpha: 0.25,
                                                  ),
                                                ],
                                              ),
                                              border: Border.all(
                                                color: Colors.white.withValues(
                                                  alpha: 0.25,
                                                ),
                                                width: 1.2,
                                              ),
                                            ),
                                            child: Material(
                                              color: Colors.transparent,
                                              child: InkWell(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                                onTap: handler.toggle,
                                                child: Icon(
                                                  playing
                                                      ? Icons.pause_rounded
                                                      : Icons
                                                            .play_arrow_rounded,
                                                  color: Colors.white,
                                                  size: 26,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                ],
                              ),
                              StreamBuilder<Duration>(
                                stream: handler.player.positionStream,
                                builder: (context, positionSnapshot) =>
                                    PulseSeekBar(
                                      duration: duration,
                                      position:
                                          positionSnapshot.data ??
                                          handler.player.position,
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        0,
                                        12,
                                        7,
                                      ),
                                      onSeek: handler.seek,
                                    ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class PulseMarqueeText extends StatefulWidget {
  const PulseMarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.gap = 32,
  });

  final String text;
  final TextStyle style;
  final double gap;

  @override
  State<PulseMarqueeText> createState() => _PulseMarqueeTextState();
}

class _PulseMarqueeTextState extends State<PulseMarqueeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  String? _configuredText;
  bool? _configuredScrolling;
  Duration? _configuredDuration;
  double _distance = 0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _configure({
    required bool scrolling,
    required double distance,
    required Duration duration,
  }) {
    if (_configuredText == widget.text &&
        _configuredScrolling == scrolling &&
        _configuredDuration == duration &&
        _distance == distance) {
      return;
    }

    _configuredText = widget.text;
    _configuredScrolling = scrolling;
    _configuredDuration = duration;
    _distance = distance;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!scrolling) {
        _controller.stop();
        _controller.value = 0;
        return;
      }
      _controller.duration = duration;
      _controller.repeat();
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final painter = TextPainter(
        text: TextSpan(text: widget.text, style: widget.style),
        maxLines: 1,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final width = constraints.maxWidth;
      if (!width.isFinite || painter.width <= width) {
        _configure(scrolling: false, distance: 0, duration: Duration.zero);
        return Text(
          widget.text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: widget.style,
        );
      }

      final distance = painter.width + widget.gap;
      final duration = Duration(
        milliseconds: (distance / 38 * 1000).round().clamp(4000, 18000).toInt(),
      );
      _configure(scrolling: true, distance: distance, duration: duration);

      return Semantics(
        label: widget.text,
        child: ExcludeSemantics(
          child: ClipRect(
            child: SizedBox(
              width: width,
              height: painter.height,
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, child) {
                  return Transform.translate(
                    offset: Offset(-_controller.value * _distance, 0),
                    child: child,
                  );
                },
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: 0,
                  maxWidth: double.infinity,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.text,
                        maxLines: 1,
                        softWrap: false,
                        style: widget.style,
                      ),
                      SizedBox(width: widget.gap),
                      Text(
                        widget.text,
                        maxLines: 1,
                        softWrap: false,
                        style: widget.style,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class PulseSeekBar extends StatefulWidget {
  const PulseSeekBar({
    super.key,
    required this.duration,
    required this.position,
    required this.onSeek,
    this.padding = EdgeInsets.zero,
  });

  final Duration duration;
  final Duration position;
  final ValueChanged<Duration> onSeek;
  final EdgeInsetsGeometry padding;

  @override
  State<PulseSeekBar> createState() => _PulseSeekBarState();
}

class _PulseSeekBarState extends State<PulseSeekBar> {
  double? _drag;

  void _preview(double dx, double width) {
    if (width > 0) setState(() => _drag = (dx / width).clamp(0.0, 1.0));
  }

  void _commit() {
    final drag = _drag;
    if (drag == null) return;
    setState(() => _drag = null);
    if (widget.duration > Duration.zero) widget.onSeek(widget.duration * drag);
  }

  @override
  Widget build(BuildContext context) {
    final duration = widget.duration;
    final position = widget.position;
    final padding = widget.padding;
    final fraction = _drag ?? (duration.inMilliseconds <= 0
        ? 0.0
        : (position.inMilliseconds / duration.inMilliseconds)
              .clamp(0.0, 1.0)
              .toDouble());
    return Padding(
      padding: padding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final thumbLeft = (width * fraction - 2)
              .clamp(0.0, (width - 4).clamp(0.0, width))
              .toDouble();
          final activeWidth = (thumbLeft - 3).clamp(0.0, width).toDouble();
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              _preview(details.localPosition.dx, width);
              _commit();
            },
            onHorizontalDragUpdate: (details) =>
                _preview(details.localPosition.dx, width),
            onHorizontalDragEnd: (_) => _commit(),
            child: SizedBox(
              height: 12,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 4,
                    child: Container(
                      height: 4,
                      decoration: BoxDecoration(
                        color: pulseSeekTrack,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    width: activeWidth,
                    top: 4,
                    child: Container(
                      height: 4,
                      decoration: BoxDecoration(
                        color: pulseRed,
                        borderRadius: const BorderRadius.horizontal(
                          left: Radius.circular(4),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: pulseRed.withValues(alpha: 0.38),
                            blurRadius: 7,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: thumbLeft,
                    top: 1,
                    child: Container(
                      width: 4,
                      height: 10,
                      decoration: BoxDecoration(
                        color: pulseRed,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 0,
                    top: 5,
                    child: Container(
                      width: 2,
                      height: 2,
                      decoration: BoxDecoration(
                        color: pulseRed.withValues(alpha: 0.8),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
