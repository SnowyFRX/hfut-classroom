import 'course.dart';

enum LivePlaybackStrategy {
  lowLatency('低延时', '优先 RTMP，减少缓冲；网络波动时可能卡顿。', .25, 100),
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
    'cache-secs': '$bufferSeconds',
    'demuxer-readahead-secs': '$bufferSeconds',
    'demuxer-max-bytes':
        '${this == smooth
            ? 16
            : this == balanced
            ? 4
            : 1}MiB',
    'demuxer-max-back-bytes': '0',
    'cache-pause': this == lowLatency ? 'no' : 'yes',
    'cache-pause-wait': this == lowLatency
        ? '0'
        : this == balanced
        ? '1'
        : '3',
    'audio-buffer': this == lowLatency ? '0.05' : '0.2',
    'vd-lavc-threads': this == lowLatency ? '1' : '0',
    'video-sync': 'audio',
    'framedrop': 'vo',
    'demuxer-lavf-o': [
      'strict=experimental',
      'allowed_extensions=ALL',
      'protocol_whitelist=[${mediaProtocols.join(',')}]',
      if (isRtmp(url)) ...[
        'rtmp_live=live',
        'rtmp_buffer=$rtmpBufferMs',
        'tcp_nodelay=1',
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
