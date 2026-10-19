import 'course.dart';

enum LivePlaybackStrategy {
  lowLatency('低延时', '优先 RTMP，保留短缓冲以吸收网络抖动。', .75, 250),
  balanced('均衡', '优先 RTMP，保留少量缓冲以应对网络波动。', 2, 500),
  smooth('流畅优先', '优先 HLS，增加缓冲；延时会更高。', 8, 3000);

  final String label;
  final String description;
  final double bufferSeconds;
  final int rtmpBufferMs;
  const LivePlaybackStrategy(
    this.label,
    this.description,
    this.bufferSeconds,
    this.rtmpBufferMs,
  );
  static LivePlaybackStrategy parse(dynamic value) =>
      values.where((s) => s.name == value).firstOrNull ?? lowLatency;

  Map<String, String> nativeOptions(String url) => {
    'cache': 'yes',
    'cache-on-disk': 'no',
    // A video surface resize makes mpv refresh its current frame. Retain a
    // short history so the refresh never becomes a network seek on RTMP.
    'demuxer-seekable-cache': 'yes',
    'cache-secs': '$bufferSeconds',
    'demuxer-readahead-secs': '$bufferSeconds',
    'demuxer-max-bytes':
        '${this == smooth
            ? 16
            : this == balanced
            ? 4
            : 1}MiB',
    'demuxer-max-back-bytes': '4MiB',
    'cache-pause': this == lowLatency ? 'no' : 'yes',
    'cache-pause-wait': this == lowLatency
        ? '0'
        : this == balanced
        ? '1'
        : '3',
    'audio-buffer': '0.2',
    'vd-lavc-threads': '0',
    'video-sync': 'audio',
    'framedrop': 'vo',
    // Sparse FLV video without audio can spend many seconds estimating FPS.
    // Codec headers identify these feeds; bound analysis instead of waiting
    // for dozens of slide frames before the player can start.
    'demuxer-lavf-analyzeduration': isRtmp(url) ? '1' : '3',
    'demuxer-lavf-probesize': '262144',
    'demuxer-lavf-buffersize': '4096',
    'stream-buffer-size': '4096',
    'demuxer-lavf-o': [
      'strict=experimental',
      'allowed_extensions=ALL',
      'protocol_whitelist=[${mediaProtocols.join(',')}]',
      if (isRtmp(url)) ...[
        'rtmp_live=live',
        'rtmp_buffer=$rtmpBufferMs',
        'tcp_nodelay=1',
        'fpsprobesize=0',
      ],
      if (isHls(url))
        'live_start_index=${this == lowLatency
            ? -1
            : this == balanced
            ? -2
            : -3}',
    ].join(','),
  };
}

enum LiveTransport {
  auto('自动回退'),
  rtmp('仅 RTMP'),
  hls('仅 HLS');

  final String label;
  const LiveTransport(this.label);
  static LiveTransport parse(dynamic value) =>
      values.where((s) => s.name == value).firstOrNull ?? auto;
}

const mediaProtocols = [
  'udp',
  'rtp',
  'tcp',
  'tls',
  'data',
  'file',
  'http',
  'https',
  'crypto',
  'rtmp',
  'rtmps',
  'rtsp',
];
bool isRtmp(String url) =>
    ['rtmp', 'rtmps'].contains(Uri.tryParse(url)?.scheme);
bool isHls(String url) =>
    Uri.tryParse(url)?.path.toLowerCase().endsWith('.m3u8') ?? false;
String mediaProtocol(String url) => isHls(url)
    ? 'HLS'
    : url.isEmpty
    ? '未连接'
    : (Uri.tryParse(url)?.scheme.toUpperCase() ?? '媒体');

List<String> liveCandidates(
  MediaSource source,
  LivePlaybackStrategy strategy,
  LiveTransport transport,
) {
  if (!source.live) return [source.url];
  final all = {
    source.url,
    ...source.alternativeUrls,
  }.where((u) => u.isNotEmpty).toList();
  if (transport == LiveTransport.rtmp) return all.where(isRtmp).toList();
  if (transport == LiveTransport.hls) return all.where(isHls).toList();
  final prefer = strategy == LivePlaybackStrategy.smooth ? isHls : isRtmp;
  return [...all.where(prefer), ...all.where((u) => !prefer(u))];
}
