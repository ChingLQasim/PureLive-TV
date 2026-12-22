import 'package:live_core/src/live_site.dart';

/// Platform ids, in the order 3.x listed its platforms (`Sites`).
abstract final class SiteIds {
  /// Bilibili.
  static const String bilibili = 'bilibili';

  /// Douyu.
  static const String douyu = 'douyu';

  /// Huya.
  static const String huya = 'huya';

  /// Douyin.
  static const String douyin = 'douyin';

  /// The search page's "all platforms" entry; not a platform.
  static const String all = 'all';

  /// Supported platforms, in display order.
  static const List<String> supported = [bilibili, douyu, huya, douyin];

  /// Voice platforms (A07.20). None of the four retained TV platforms are
  /// voice-only.
  static const Set<String> voiceLive = {};

  /// Platforms retired in 3.2.8 (hard to maintain, niche or unusable).
  /// Stored follows, history and links for them stay readable and are shown
  /// as retired instead of failing as unknown. Kick, retired in 3.2.11
  /// (Cloudflare refuses dart:io's TLS), is supported again (UPGRADES X-1,
  /// M4.34): its API goes through Android's system TLS.
  static const Set<String> retired = {
    'huajiao',
    'openrec',
    'ttinglive',
    'popkontv',
    'shopeelive',
    'vkvideolive',
    'nimotv',
    'dailymotion',
    'rumble',
    'goodgame',
    'taobaolive',
  };

  /// Web hosts of the retired platforms, so a shared link is answered with
  /// "retired" instead of being ignored as unrecognised text.
  static const Set<String> retiredHosts = {
    'huajiao.com',
    'openrec.tv',
    'flextv.co.kr',
    'ttinglive.com',
    'popkontv.com',
    'goodgame.ru',
    'vkvideo.ru',
    'vkplay.live',
    'dailymotion.com',
    'dai.ly',
    'rumble.com',
    'nimo.tv',
    'shopee.co.id',
    'taobao.com',
    'm.tb.cn',
  };

  /// Platforms whose room id is a user name that the platform itself matches
  /// without regard to case, so room identity ignores case there
  /// (`LiveRoom.identityKeyFor`; docs/E-直播平台/E05-平台框架和模型/E05.2-模型扩展/record.md). The room id
  /// keeps the spelling it was stored with; only comparisons fold it.
  ///
  /// - Douyu: a rid or 靓号 (digits) or an alias. The room page redirects an
  ///   alias in any case to the same rid (`lpl`, `LPL`, `Lpl` → 288016,
  ///   M4.U.2).
  ///
  /// Not included: numeric ids (case does not apply), and ids whose case rule
  /// the platform has not shown: Huya aliases.
  static const Set<String> caseInsensitiveRoomIds = {douyu};

  /// Whether rooms of [platform] are identified without regard to the room
  /// id's case (see [caseInsensitiveRoomIds]).
  static bool ignoresRoomIdCase(String platform) => caseInsensitiveRoomIds.contains(platform.trim().toLowerCase());

  static final Set<String> _supported = supported.toSet();

  /// Whether [id] is a supported platform (case and spaces ignored).
  static bool isSupported(String id) => _supported.contains(id.trim().toLowerCase());

  /// Whether [id] is a retired platform.
  static bool isRetired(String id) => retired.contains(id.trim().toLowerCase());

  /// Whether [text] contains a link to a retired platform.
  static bool isRetiredLink(String text) {
    for (final match in RegExp(r'https?://[^\s]+', caseSensitive: false).allMatches(text)) {
      final host = Uri.tryParse(match.group(0)!)?.host.toLowerCase() ?? '';
      if (retiredHosts.any((root) => host == root || host.endsWith('.$root'))) return true;
    }
    return false;
  }
}

/// One adapter per platform, created on first use and then kept.
///
/// 3.x built all 34 adapters on every read of `Sites.supportSites` and a
/// fresh adapter on every `Sites.of`, which threw away per-platform session
/// caches (Kuaishou's session cookie, for example) on each lookup.
final class SiteRegistry {
  /// A registry that builds adapters with [factories], keyed by platform id.
  /// Only supported ids are listed; the order is [SiteIds.supported].
  new(Map<String, LiveSite Function()> factories) : _factories = Map.unmodifiable(factories);

  final Map<String, LiveSite Function()> _factories;
  final Map<String, LiveSite> _sites = {};

  /// Platform ids with an adapter, in display order.
  List<String> get ids => [
    for (final id in SiteIds.supported)
      if (_factories.containsKey(id)) id,
  ];

  /// Every adapter, in display order.
  List<LiveSite> get sites => [for (final id in ids) of(id)];

  /// The adapter of [id] (case and spaces ignored); throws [ArgumentError]
  /// for a platform without one.
  LiveSite of(String id) => maybeOf(id) ?? (throw ArgumentError.value(id, 'id', 'Unsupported live site'));

  /// The adapter of [id], or null.
  LiveSite? maybeOf(String id) {
    final key = id.trim().toLowerCase();
    final existing = _sites[key];
    if (existing != null) return existing;
    final factory = _factories[key];
    if (factory == null) return null;
    return _sites[key] = factory();
  }

  /// The platforms of the user's platform list [saved] (the "hot areas"
  /// setting) that have an adapter, in the saved order without duplicates.
  List<String> availableIds(Iterable<String> saved) {
    final seen = <String>{};
    return [
      for (final raw in saved)
        if (raw.trim().toLowerCase() case final id when seen.add(id) && _factories.containsKey(id)) id,
    ];
  }
}
