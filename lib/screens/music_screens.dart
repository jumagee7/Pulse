import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_chrome_cast/flutter_chrome_cast.dart';

import '../models/track.dart';
import '../services/download_store.dart';
import '../services/lyrics_service.dart';
import '../services/music_handler.dart';
import '../services/cast_service.dart';
import 'lyrics_sheet.dart';
import '../widgets/pulse_widgets.dart';

typedef PlayTrack = void Function(Track track, List<Track> queue);

enum LibrarySortOption {
  recent('Recently added'),
  oldest('Oldest added'),
  title('Title (A-Z)'),
  artist('Artist (A-Z)'),
  shortest('Shortest first');

  const LibrarySortOption(this.label);

  final String label;
}

/// How songs are rendered in list-based screens: as rounded cards or as
/// compact rows (the style used by Discover and library search).
enum SongDisplayStyle {
  cards('Cards'),
  plain('List');

  const SongDisplayStyle(this.label);

  final String label;
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.tracks,
    required this.playlists,
    required this.onPlay,
    required this.onScan,
    required this.onSearch,
    required this.onOpenSettings,
    required this.onOpenLibrary,
    required this.onOpenLiked,
    required this.onOpenVideos,
    this.onOpenDownloads,
    required this.onCreatePlaylist,
    required this.onPlaylistTap,
    required this.onMore,
    required this.currentTrackId,
    required this.isPlaying,
    this.songDisplayStyle = SongDisplayStyle.cards,
    this.bottomContentInset = 28,
  });

  final List<Track> tracks;
  final List<PulsePlaylist> playlists;
  final PlayTrack onPlay;
  final VoidCallback onScan;
  final VoidCallback onSearch;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenLibrary;
  final VoidCallback onOpenLiked;
  final VoidCallback onOpenVideos;
  final VoidCallback? onOpenDownloads;
  final VoidCallback onCreatePlaylist;
  final ValueChanged<PulsePlaylist> onPlaylistTap;
  final ValueChanged<Track> onMore;
  final String? currentTrackId;
  final bool isPlaying;
  final SongDisplayStyle songDisplayStyle;
  final double bottomContentInset;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
          child: PulsePageHeader(
            title: 'Home',
            leading: IconButton(
              tooltip: 'Search your music',
              onPressed: onSearch,
              icon: const Icon(Icons.search_rounded, color: pulseMuted),
            ),
            trailing: IconButton(
              tooltip: 'Settings',
              onPressed: onOpenSettings,
              icon: const Icon(Icons.settings_outlined, color: pulseMuted),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                const _HomeFilterChip(label: 'All', selected: true),
                const SizedBox(width: 8),
                _HomeFilterChip(label: 'Liked', onTap: onOpenLiked),
                const SizedBox(width: 8),
                _HomeFilterChip(label: 'Playlists', onTap: onOpenLibrary),
                if (onOpenDownloads != null) ...[
                  const SizedBox(width: 8),
                  _HomeFilterChip(label: 'Downloads', onTap: onOpenDownloads),
                ],
                const SizedBox(width: 8),
                _HomeFilterChip(label: 'Videos', onTap: onOpenVideos),
              ],
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(20, 8, 20, bottomContentInset),
            children: [
              if (tracks.isEmpty) ...[
                const SizedBox(height: 22),
                _emptyLibrary(context),
              ] else ...[
                const SizedBox(height: 23),
                PulseSectionTitle(title: 'Jump Back In'),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: tracks.length.clamp(0, 6).toInt(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    mainAxisExtent: 62,
                  ),
                  itemBuilder: (context, index) => _JumpBackCard(
                    track: tracks[index],
                    onTap: () => onPlay(tracks[index], tracks),
                  ),
                ),
                const SizedBox(height: 25),
                PulseSectionTitle(
                  title: playlists.isEmpty
                      ? 'Recently added'
                      : 'Curated for You',
                  trailing: playlists.isEmpty ? 'See all' : 'New',
                  onTrailing: playlists.isEmpty ? onSearch : onCreatePlaylist,
                ),
                SizedBox(
                  height: 212,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: playlists.isEmpty
                        ? tracks.take(5).length
                        : playlists.length.clamp(0, 5).toInt(),
                    separatorBuilder: (context, index) =>
                        const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      if (playlists.isEmpty) {
                        final track = tracks[index];
                        return _CuratedCard(
                          title: track.title,
                          subtitle: track.artist,
                          artworkUri: track.artworkUri,
                          mediaUri: track.path,
                          seed: track.id.hashCode,
                          onTap: () => onPlay(track, tracks),
                        );
                      }
                      final playlist = playlists[index];
                      final playlistTracks = tracks
                          .where(
                            (track) => playlist.trackIds.contains(track.id),
                          )
                          .toList();
                      return _CuratedCard(
                        title: playlist.name,
                        subtitle:
                            '${playlist.trackIds.length} ${playlist.trackIds.length == 1 ? 'track' : 'tracks'}',
                        artworkUri: playlistTracks.isEmpty
                            ? null
                            : playlistTracks.first.artworkUri,
                        mediaUri: playlistTracks.isEmpty
                            ? null
                            : playlistTracks.first.path,
                        seed: playlist.id.hashCode,
                        onTap: () => onPlaylistTap(playlist),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 18),
                PulseSectionTitle(
                  title: 'Your music',
                  trailing: 'See all',
                  onTrailing: onSearch,
                ),
                for (var index = 0; index < tracks.length && index < 5; index++)
                  _songEntry(
                    track: tracks[index],
                    index: index,
                    queue: tracks,
                    isPlaying: isPlaying && currentTrackId == tracks[index].id,
                  ),
              ],
            ],
          ),
        ),
      ],
    ),
  );

  Widget _songEntry({
    required Track track,
    required int index,
    required List<Track> queue,
    required bool isPlaying,
  }) {
    if (songDisplayStyle == SongDisplayStyle.plain) {
      return PulseTrackTile(
        track: track,
        index: index,
        isPlaying: isPlaying,
        onTap: () => onPlay(track, queue),
        onMore: () => onMore(track),
      );
    }
    return PulseSongCard(
      track: track,
      isPlaying: isPlaying,
      onTap: () => onPlay(track, queue),
      onMore: () => onMore(track),
    );
  }

  Widget _emptyLibrary(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: pulseSurface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
    ),
    child: Column(
      children: [
        Icon(Icons.library_music_outlined, color: pulseRed, size: 30),
        const SizedBox(height: 10),
        const Text(
          'Start with your own music',
          style: TextStyle(
            color: pulseText,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Scan audio files stored on your device.',
          textAlign: TextAlign.center,
          style: TextStyle(color: pulseMuted, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 12),
        TextButton(onPressed: onScan, child: const Text('Scan device')),
      ],
    ),
  );
}

class _HomeFilterChip extends StatelessWidget {
  const _HomeFilterChip({
    required this.label,
    this.selected = false,
    this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pulseThemePalette,
    builder: (context, _) => Material(
      color: Colors.transparent,
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: selected ? null : (_) => onTap?.call(),
        showCheckmark: false,
        padding: const EdgeInsets.symmetric(horizontal: 5),
        backgroundColor: pulseSurface,
        selectedColor: pulseRed.withValues(alpha: 0.16),
        side: BorderSide(
          color: selected ? pulseRed.withValues(alpha: 0.48) : pulseRaised,
        ),
        labelStyle: TextStyle(
          color: selected ? pulseRed : pulseMuted,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

class _JumpBackCard extends StatelessWidget {
  const _JumpBackCard({required this.track, required this.onTap});

  final Track track;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: pulseRaised,
    borderRadius: BorderRadius.circular(12),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Row(
          children: [
            PulseArtwork(
              size: 46,
              seed: track.id.hashCode,
              artworkUri: track.artworkUri,
              mediaUri: track.path,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                track.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: pulseText,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    pulseRed.withValues(alpha: 0.45),
                    pulseRed.withValues(alpha: 0.25),
                  ],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.25),
                  width: 1.2,
                ),
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 23,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _CuratedCard extends StatelessWidget {
  const _CuratedCard({
    required this.title,
    required this.subtitle,
    required this.artworkUri,
    required this.mediaUri,
    required this.seed,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final String? artworkUri;
  final String? mediaUri;
  final int seed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 168,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: SizedBox(
              width: double.infinity,
              child: PulseArtwork(
                size: 168,
                seed: seed,
                artworkUri: artworkUri,
                mediaUri: mediaUri,
                borderRadius: 16,
              ),
            ),
          ),
          const SizedBox(height: 9),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: pulseText,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: pulseMuted, fontSize: 11),
          ),
        ],
      ),
    ),
  );
}

class PulseSongCard extends StatelessWidget {
  const PulseSongCard({
    super.key,
    required this.track,
    required this.isPlaying,
    required this.onTap,
    required this.onMore,
    this.downloads,
  });

  final Track track;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback onMore;
  final DownloadStore? downloads;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      key: Key('song-card-${track.id}'),
      color: pulseCard,
      borderRadius: BorderRadius.circular(17),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Row(
            children: [
              Stack(
                children: [
                  PulseArtwork(
                    size: 56,
                    seed: track.id.hashCode,
                    artworkUri: track.artworkUri,
                    mediaUri: track.path,
                    borderRadius: 12,
                    preferExactArtwork: true,
                  ),
                  if (isPlaying)
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: Container(
                        width: 24,
                        height: 21,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.74),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: const PulsePlayingIndicator(size: 13),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: pulseText,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      track.durationMs > 0
                          ? '${track.artist}  •  ${_formatDuration(Duration(milliseconds: track.durationMs))}'
                          : track.artist,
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
                tooltip: 'More options',
                onPressed: onMore,
                icon: const Icon(Icons.more_vert, color: pulseMuted, size: 21),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
    this.seed = 0,
    this.artworkUri,
    this.mediaUri,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;
  final int seed;
  final String? artworkUri;
  final String? mediaUri;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: pulseCard,
      borderRadius: BorderRadius.circular(17),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Row(
            children: [
              if (artworkUri == null)
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.13),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: color),
                )
              else
                PulseArtwork(
                  size: 56,
                  seed: seed,
                  artworkUri: artworkUri,
                  mediaUri: mediaUri,
                  borderRadius: 12,
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: pulseText,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: pulseMuted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: pulseMuted, size: 22),
            ],
          ),
        ),
      ),
    ),
  );
}

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.tracks,
    required this.onPlay,
    required this.onMore,
    required this.onOpenSettings,
    required this.currentTrackId,
    required this.isPlaying,
    this.songDisplayStyle = SongDisplayStyle.cards,
    this.bottomContentInset = 28,
  });

  final List<Track> tracks;
  final PlayTrack onPlay;
  final ValueChanged<Track> onMore;
  final VoidCallback onOpenSettings;
  final String? currentTrackId;
  final bool isPlaying;
  final SongDisplayStyle songDisplayStyle;
  final double bottomContentInset;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final results = widget.tracks.where((track) {
      final query = _query.trim().toLowerCase();
      return query.isEmpty ||
          track.title.toLowerCase().contains(query) ||
          track.artist.toLowerCase().contains(query);
    }).toList();
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    onChanged: (value) => setState(() => _query = value),
                    style: const TextStyle(color: pulseText, fontSize: 14),
                    decoration: InputDecoration(
                      hintText: 'Songs, artists in your library',
                      hintStyle: const TextStyle(color: pulseMuted),
                      prefixIcon: Icon(Icons.search, color: pulseRed),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              onPressed: () {
                                _controller.clear();
                                setState(() => _query = '');
                              },
                              icon: const Icon(Icons.close, color: pulseMuted),
                            ),
                      filled: true,
                      fillColor: pulseSurface,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                      isDense: true,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: widget.onOpenSettings,
                  icon: const Icon(Icons.settings_outlined, color: pulseMuted),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                20,
                8,
                20,
                widget.bottomContentInset,
              ),
              children: [
                if (widget.tracks.isEmpty)
                  _ScreenEmpty(
                    icon: Icons.search_rounded,
                    title: 'Your next favorite is waiting',
                    message: 'Scan your device to find audio files.',
                  )
                else if (results.isEmpty)
                  _ScreenEmpty(
                    icon: Icons.manage_search_rounded,
                    title: 'No matches',
                    message: 'Try a different title or artist.',
                  )
                else ...[
                  PulseSectionTitle(
                    title: _query.isEmpty
                        ? 'Your music'
                        : '${results.length} results',
                  ),
                  for (var index = 0; index < results.length; index++)
                    if (widget.songDisplayStyle == SongDisplayStyle.plain)
                      PulseTrackTile(
                        track: results[index],
                        index: index,
                        isPlaying:
                            widget.isPlaying &&
                            widget.currentTrackId == results[index].id,
                        onTap: () => widget.onPlay(results[index], results),
                        onMore: () => widget.onMore(results[index]),
                      )
                    else
                      PulseSongCard(
                        track: results[index],
                        isPlaying:
                            widget.isPlaying &&
                            widget.currentTrackId == results[index].id,
                        onTap: () => widget.onPlay(results[index], results),
                        onMore: () => widget.onMore(results[index]),
                      ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.tracks,
    required this.favorites,
    required this.playlists,
    required this.showPlaylistsOnly,
    required this.showLiked,
    this.showDownloads = false,
    this.downloads = const [],
    this.downloadStore,
    this.onRefresh,
    required this.onToggleLiked,
    required this.onPlay,
    required this.onCreatePlaylist,
    required this.onPlaylistTap,
    required this.onMore,
    required this.sortOption,
    required this.onSortChanged,
    required this.onSearch,
    required this.onOpenSettings,
    required this.currentTrackId,
    required this.isPlaying,
    this.songDisplayStyle = SongDisplayStyle.cards,
    this.bottomContentInset = 28,
  });

  final List<Track> tracks;
  final Set<String> favorites;
  final List<PulsePlaylist> playlists;
  final bool showPlaylistsOnly;
  final bool showLiked;
  final bool showDownloads;
  final List<Track> downloads;
  final DownloadStore? downloadStore;
  final Future<void> Function()? onRefresh;
  final VoidCallback onToggleLiked;
  final PlayTrack onPlay;
  final VoidCallback onCreatePlaylist;
  final ValueChanged<PulsePlaylist> onPlaylistTap;
  final ValueChanged<Track> onMore;
  final LibrarySortOption sortOption;
  final ValueChanged<LibrarySortOption> onSortChanged;
  final VoidCallback onSearch;
  final VoidCallback onOpenSettings;
  final String? currentTrackId;
  final bool isPlaying;
  final SongDisplayStyle songDisplayStyle;
  final double bottomContentInset;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  Track? _playlistArtworkTrack(PulsePlaylist playlist) {
    for (final track in widget.tracks) {
      if (playlist.trackIds.contains(track.id) && track.artworkUri != null) {
        return track;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final sortedTracks = _sortedTracks();
    final visibleTracks = widget.showDownloads
        ? widget.downloads
        : widget.showLiked
        ? sortedTracks
              .where((track) => widget.favorites.contains(track.id))
              .toList()
        : sortedTracks;
    return SafeArea(
      child: Column(
        children: [
          PulsePageHeader(
            title: 'Library',
            leading: IconButton(
              tooltip: 'Search your music',
              onPressed: widget.onSearch,
              icon: const Icon(Icons.search_rounded, color: pulseMuted),
            ),
            trailing: IconButton(
              tooltip: 'Settings',
              onPressed: widget.onOpenSettings,
              icon: const Icon(Icons.settings_outlined, color: pulseMuted),
            ),
            titleWidget: PopupMenuButton<LibrarySortOption>(
              tooltip: 'Library options',
              onSelected: widget.onSortChanged,
              itemBuilder: (context) => [
                for (final option in LibrarySortOption.values)
                  PopupMenuItem<LibrarySortOption>(
                    value: option,
                    child: Row(
                      children: [
                        Icon(
                          widget.sortOption == option
                              ? Icons.check_rounded
                              : Icons.sort_rounded,
                          color: widget.sortOption == option
                              ? pulseRed
                              : pulseMuted,
                          size: 18,
                        ),
                        const SizedBox(width: 10),
                        Text(option.label),
                      ],
                    ),
                  ),
              ],
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Library',
                    style: TextStyle(
                      color: pulseText,
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  SizedBox(width: 2),
                  Icon(Icons.expand_more_rounded, color: pulseMuted, size: 20),
                ],
              ),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: widget.onRefresh ?? () async {},
              color: pulseRed,
              backgroundColor: pulseCard,
              child: widget.showPlaylistsOnly
                  ? ListView.builder(physics: const AlwaysScrollableScrollPhysics(), padding: EdgeInsets.fromLTRB(20,0,20,widget.bottomContentInset), itemCount: widget.playlists.isEmpty ? 1 : widget.playlists.length, itemBuilder: (context,index) {
                      if (widget.playlists.isEmpty) return _CollectionCard(icon: Icons.add_rounded,title:'Create your first playlist',subtitle:'Group songs for any mood',color:pulseRed,onTap:widget.onCreatePlaylist);
                      final playlist=widget.playlists[index]; final art=_playlistArtworkTrack(playlist);
                      return _CollectionCard(icon:Icons.queue_music_rounded,title:playlist.name,subtitle:'${playlist.trackIds.length} ${playlist.trackIds.length==1?'track':'tracks'}  •  On this device',color:pulseRed,seed:playlist.id.hashCode,artworkUri:art?.artworkUri,mediaUri:art?.path,onTap:()=>widget.onPlaylistTap(playlist));
                    })
                  : visibleTracks.isEmpty
                  ? ListView(physics:const AlwaysScrollableScrollPhysics(),padding:EdgeInsets.fromLTRB(20,0,20,widget.bottomContentInset),children:[_ScreenEmpty(icon:widget.showDownloads?Icons.download_outlined:widget.showLiked?Icons.favorite_border:Icons.library_music,title:widget.showDownloads?'No downloads yet':widget.showLiked?'No liked songs yet':'Your library is empty',message:widget.showDownloads?'Download songs from Discover to play them offline.':widget.showLiked?'Use a song’s actions to add it to Liked Songs.':'Scan your device to find audio files.')])
                  : ListView.builder(physics:const AlwaysScrollableScrollPhysics(),padding:EdgeInsets.fromLTRB(20,0,20,widget.bottomContentInset),itemCount:visibleTracks.length,itemBuilder:(context,index)=>_songEntry(track:visibleTracks[index],index:index,queue:visibleTracks,isPlaying:widget.isPlaying&&widget.currentTrackId==visibleTracks[index].id)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _songEntry({
    required Track track,
    required int index,
    required List<Track> queue,
    required bool isPlaying,
  }) {
    if (widget.songDisplayStyle == SongDisplayStyle.plain) {
      return PulseTrackTile(
        track: track,
        index: index,
        isPlaying: isPlaying,
        onTap: () => widget.onPlay(track, queue),
        onMore: () => widget.onMore(track),
        downloads: widget.downloadStore,
      );
    }
    return PulseSongCard(
      track: track,
      isPlaying: isPlaying,
      onTap: () => widget.onPlay(track, queue),
      onMore: () => widget.onMore(track),
      downloads: widget.downloadStore,
    );
  }

  List<Track> _sortedTracks() {
    final tracks = List<Track>.from(widget.tracks);
    switch (widget.sortOption) {
      case LibrarySortOption.recent:
        break;
      case LibrarySortOption.oldest:
        tracks.setAll(0, tracks.reversed);
      case LibrarySortOption.title:
        tracks.sort(
          (first, second) =>
              first.title.toLowerCase().compareTo(second.title.toLowerCase()),
        );
      case LibrarySortOption.artist:
        tracks.sort(
          (first, second) =>
              first.artist.toLowerCase().compareTo(second.artist.toLowerCase()),
        );
      case LibrarySortOption.shortest:
        tracks.sort(
          (first, second) => first.durationMs.compareTo(second.durationMs),
        );
    }
    return tracks;
  }
}

class NowPlayingScreen extends StatelessWidget {
  const NowPlayingScreen({
    super.key,
    required this.handler,
    required this.tracks,
    required this.favorites,
    required this.onFavorite,
    required this.onScan,
    required this.onQueue,
    required this.onCollapse,
    required this.onCast,
    required this.onTogglePlayback,
    required this.onSeek,
    required this.onSkipNext,
    required this.onSkipPrevious,
    required this.lyricsService,
  });

  final PulseAudioHandler handler;
  final List<Track> tracks;
  final Set<String> favorites;
  final ValueChanged<String> onFavorite;
  final VoidCallback onScan;
  final VoidCallback onQueue;
  final VoidCallback onCollapse;
  final VoidCallback onCast;
  final VoidCallback onTogglePlayback;
  final ValueChanged<Duration> onSeek;
  final VoidCallback onSkipNext;
  final VoidCallback onSkipPrevious;
  final LyricsService lyricsService;

  @override
  Widget build(BuildContext context) => _SwipeDownToLibrary(
    onDismiss: onCollapse,
    child: SafeArea(
      child: StreamBuilder<MediaItem?>(
        stream: handler.mediaItem,
        builder: (context, mediaSnapshot) {
          final item = mediaSnapshot.data;
          if (item == null) {
            return _noTrack(context);
          }
          Track? track;
          for (final entry in tracks) {
            if (entry.id == item.id) {
              track = entry;
              break;
            }
          }
          final duration =
              item.duration ?? handler.player.duration ?? Duration.zero;
          return StreamBuilder<PlaybackState>(
            stream: handler.playbackState,
            builder: (context, stateSnapshot) {
              final playing = stateSnapshot.data?.playing ?? false;
              final shuffle =
                  stateSnapshot.data?.shuffleMode ==
                  AudioServiceShuffleMode.all;
              final repeatMode =
                  stateSnapshot.data?.repeatMode ?? AudioServiceRepeatMode.none;
              return LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxHeight < 600;
                  final controlSize = compact ? 56.0 : 64.0;
                  return Padding(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      compact ? 2 : 8,
                      20,
                      compact ? 4 : 8,
                    ),
                    child: Column(
                      children: [
                        PulsePageHeader(
                          title: 'Now Playing',
                          leading: IconButton(
                            tooltip: 'Collapse player',
                            onPressed: onCollapse,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              color: pulseMuted,
                              size: 29,
                            ),
                          ),
                          trailing: StreamBuilder<dynamic>(
                            stream: GoogleCastSessionManager.instance.currentSessionStream,
                            builder: (context, sessionSnapshot) {
                              final connected = PulseCastService.instance.isConnected;
                              return IconButton(
                                tooltip: connected ? 'Casting' : 'Cast',
                                onPressed: onCast,
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  connected ? Icons.cast_connected : Icons.cast,
                                  color: connected ? pulseRed : pulseMuted,
                                ),
                              );
                            },
                          ),
                        ),
                        Expanded(
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: 350,
                                maxHeight: 350,
                              ),
                              child: AspectRatio(
                                aspectRatio: 1,
                                child: _LargeArtwork(
                                  seed: item.id.hashCode,
                                  artworkUri: item.artUri?.toString(),
                                  mediaUri: item.extras?['path'] as String?,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  PulseMarqueeText(
                                    text: item.title,
                                    style: TextStyle(
                                      color: pulseText,
                                      fontSize: compact ? 20 : 23,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.5,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    item.artist ?? 'Unknown artist',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: pulseRed,
                                      fontSize: compact ? 13 : 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: track == null
                                  ? 'Like song'
                                  : favorites.contains(track.id)
                                  ? 'Remove from Liked Songs'
                                  : 'Like song',
                              onPressed: () => onFavorite(item.id),
                              icon: Icon(
                                track != null && favorites.contains(track.id)
                                    ? Icons.favorite
                                    : Icons.favorite_border,
                                color:
                                    track != null &&
                                        favorites.contains(track.id)
                                    ? pulseRed
                                    : pulseMuted,
                                size: 27,
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: compact ? 1 : 5),
                        StreamBuilder<Duration>(
                          stream: GoogleCastRemoteMediaClient.instance.playerPositionStream,
                          builder: (context, castPositionSnapshot) =>
                              StreamBuilder<Duration>(
                            stream: handler.player.positionStream,
                            builder: (context, positionSnapshot) =>
                                StreamBuilder(
                            stream: GoogleCastRemoteMediaClient.instance.mediaStatusStream,
                            builder: (context, castSnapshot) {
                              final casting = PulseCastService.instance.isConnected;
                              final position = casting
                                  ? castPositionSnapshot.data ?? GoogleCastRemoteMediaClient.instance.playerPosition
                                  : positionSnapshot.data ?? Duration.zero;
                              final shownDuration = casting
                                  ? castSnapshot.data?.mediaInformation?.duration ?? duration
                                  : duration;
                              return Column(
                                children: [
                                  PulseSeekBar(
                                    duration: shownDuration,
                                    position: position,
                                    onSeek: onSeek,
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 3),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          _formatDuration(position),
                                          style: const TextStyle(color: pulseMuted, fontSize: 11),
                                        ),
                                        Text(
                                          _formatDuration(shownDuration),
                                          style: const TextStyle(color: pulseMuted, fontSize: 11),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                              ),
                        SizedBox(height: compact ? 3 : 8),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 2 : 7,
                            vertical: compact ? 3 : 6,
                          ),
                          decoration: BoxDecoration(
                            color: pulseSurface,
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              IconButton(
                                tooltip: shuffle
                                    ? 'Turn shuffle off'
                                    : 'Shuffle',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => handler.setShuffleMode(
                                  shuffle
                                      ? AudioServiceShuffleMode.none
                                      : AudioServiceShuffleMode.all,
                                ),
                                icon: Icon(
                                  Icons.shuffle_rounded,
                                  color: shuffle ? pulseRed : pulseMuted,
                                ),
                              ),
                              IconButton(
                                tooltip: 'Previous track',
                                visualDensity: VisualDensity.compact,
                                onPressed: onSkipPrevious,
                                icon: const Icon(
                                  Icons.skip_previous_rounded,
                                  color: pulseText,
                                  size: 29,
                                ),
                              ),
                              SizedBox(
                                width: controlSize,
                                height: controlSize,
                                child: FilledButton(
                                  onPressed: onTogglePlayback,
                                  style: FilledButton.styleFrom(
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    backgroundColor: pulseRed,
                                    foregroundColor: Colors.white,
                                    padding: EdgeInsets.zero,
                                    elevation: 7,
                                    shadowColor: pulseRed.withValues(
                                      alpha: 0.42,
                                    ),
                                  ),
                                  child: StreamBuilder(
                                    stream: GoogleCastRemoteMediaClient.instance.mediaStatusStream,
                                    builder: (context, castSnapshot) {
                                      final castPlaying = PulseCastService.instance.isConnected
                                          ? castSnapshot.data?.playerState == CastMediaPlayerState.playing
                                          : playing;
                                      return Icon(
                                        castPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                        size: 34,
                                      );
                                    },
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Next track',
                                visualDensity: VisualDensity.compact,
                                onPressed: onSkipNext,
                                icon: const Icon(
                                  Icons.skip_next_rounded,
                                  color: pulseText,
                                  size: 29,
                                ),
                              ),
                              IconButton(
                                tooltip:
                                    repeatMode == AudioServiceRepeatMode.one
                                    ? 'Repeat off'
                                    : 'Repeat track',
                                visualDensity: VisualDensity.compact,
                                onPressed: () {
                                  final next =
                                      repeatMode == AudioServiceRepeatMode.none
                                      ? AudioServiceRepeatMode.all
                                      : repeatMode == AudioServiceRepeatMode.all
                                      ? AudioServiceRepeatMode.one
                                      : AudioServiceRepeatMode.none;
                                  handler.setRepeatMode(next);
                                },
                                icon: Icon(
                                  repeatMode == AudioServiceRepeatMode.one
                                      ? Icons.repeat_one_rounded
                                      : Icons.repeat_rounded,
                                  color:
                                      repeatMode == AudioServiceRepeatMode.none
                                      ? pulseMuted
                                      : pulseRed,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: compact ? 5 : 10),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: compact ? 42 : 48,
                                child: FilledButton.tonalIcon(
                                  onPressed: onQueue,
                                  icon: const Icon(Icons.queue_music_rounded),
                                  label: const Text('Queue'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: pulseSurface,
                                    foregroundColor: pulseText,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: SizedBox(
                                height: compact ? 42 : 48,
                                child: FilledButton.tonalIcon(
                                  onPressed: () =>
                                      _openLyrics(context, item, duration),
                                  icon: const Icon(Icons.lyrics_rounded),
                                  label: const Text('Lyrics'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: pulseSurface,
                                    foregroundColor: pulseRed,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    ),
  );

  void _openLyrics(BuildContext context, MediaItem item, Duration duration) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pulseBackground,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.88,
        child: LyricsSheet(
          title: item.title,
          artist: item.artist ?? 'Unknown artist',
          album: item.album,
          duration: duration,
          positionStream: handler.player.positionStream,
          service: lyricsService,
        ),
      ),
    );
  }

  Widget _noTrack(BuildContext context) => Column(
    children: [
      PulsePageHeader(
        title: 'Now Playing',
        leading: IconButton(
          tooltip: 'Collapse player',
          onPressed: onCollapse,
          icon: const Icon(
            Icons.keyboard_arrow_down_rounded,
            color: pulseMuted,
          ),
        ),
        trailing: IconButton(
          tooltip: 'Cast',
          onPressed: onCast,
          icon: const Icon(Icons.cast, color: pulseMuted),
        ),
      ),
      Expanded(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const PulseLogo(size: 76),
                const SizedBox(height: 20),
                const Text(
                  'Nothing playing yet',
                  style: TextStyle(
                    color: pulseText,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Choose a song from your library or bring in music from your device.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: pulseMuted, height: 1.5),
                ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: onScan,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Scan device'),
                ),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}

class _SwipeDownToLibrary extends StatefulWidget {
  const _SwipeDownToLibrary({required this.onDismiss, required this.child});

  final VoidCallback onDismiss;
  final Widget child;

  @override
  State<_SwipeDownToLibrary> createState() => _SwipeDownToLibraryState();
}

class _SwipeDownToLibraryState extends State<_SwipeDownToLibrary>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  Animation<double> _offsetAnimation = const AlwaysStoppedAnimation(0);
  double _dragOffset = 0;
  bool _isTracking = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _startDrag(DragStartDetails details) {
    _controller.stop();
    setState(() {
      _isTracking = true;
      _dragOffset = 0;
    });
  }

  void _updateDrag(DragUpdateDetails details) {
    if (!_isTracking) return;
    setState(() {
      _dragOffset = (_dragOffset + details.delta.dy).clamp(0.0, 240.0);
    });
  }

  void _endDrag(DragEndDetails details) {
    if (!_isTracking) return;
    final size = MediaQuery.sizeOf(context);
    final shouldDismiss =
        _dragOffset > 90 || (details.primaryVelocity ?? 0) > 700;
    _isTracking = false;
    final target = shouldDismiss ? size.height : 0.0;
    final distance = (target - _dragOffset).abs();
    final velocity = (details.primaryVelocity ?? 0).abs();
    final durationMs = velocity > 700
        ? (distance / velocity * 1000).round()
        : (distance / size.height * 260).round();
    _animateTo(
      target,
      from: _dragOffset,
      duration: Duration(milliseconds: durationMs.clamp(120, 300).toInt()),
      onComplete: shouldDismiss ? widget.onDismiss : null,
    );
  }

  void _cancelDrag() {
    if (!_isTracking) return;
    _isTracking = false;
    _animateTo(
      0,
      from: _dragOffset,
      duration: const Duration(milliseconds: 180),
    );
  }

  void _animateTo(
    double target, {
    required double from,
    required Duration duration,
    VoidCallback? onComplete,
  }) {
    _offsetAnimation = Tween<double>(
      begin: from,
      end: target,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
    _controller
      ..duration = duration
      ..forward(from: 0).whenComplete(() {
        if (!mounted) return;
        if (onComplete != null) {
          onComplete();
        } else {
          setState(() => _dragOffset = 0);
        }
      });
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onVerticalDragStart: _startDrag,
    onVerticalDragUpdate: _updateDrag,
    onVerticalDragEnd: _endDrag,
    onVerticalDragCancel: _cancelDrag,
    child: AnimatedBuilder(
      animation: _controller,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final offset = _isTracking ? _dragOffset : _offsetAnimation.value;
        final opacity = (1 - offset / 500).clamp(0.0, 1.0);
        return Transform.translate(
          offset: Offset(0, offset),
          child: Opacity(opacity: opacity, child: child),
        );
      },
    ),
  );
}

class _LargeArtwork extends StatelessWidget {
  const _LargeArtwork({
    required this.seed,
    required this.artworkUri,
    required this.mediaUri,
  });

  final int seed;
  final String? artworkUri;
  final String? mediaUri;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: pulseRed.withValues(alpha: 0.6), width: 0.8),
        boxShadow: [
          BoxShadow(
            color: pulseRed.withValues(alpha: 0.14),
            blurRadius: 22,
            spreadRadius: 1,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(29),
        child: PulseArtwork(
          size: 350,
          seed: seed,
          artworkUri: artworkUri,
          mediaUri: mediaUri,
          borderRadius: 29,
          preferExactArtwork: true,
        ),
      ),
    );
  }
}

class _ScreenEmpty extends StatelessWidget {
  const _ScreenEmpty({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: pulseSurface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
    ),
    child: Column(
      children: [
        Icon(icon, color: pulseRed, size: 30),
        const SizedBox(height: 10),
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: pulseText,
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(color: pulseMuted, fontSize: 12, height: 1.5),
        ),
      ],
    ),
  );
}

String _formatDuration(Duration duration) {
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
