import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:live_cli/live_cli.dart';
import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';
import 'package:test/test.dart';

import 'fakes.dart';

PatrolOptions _parse(List<String> arguments) {
  final parser = ArgParser();
  addPatrolOptions(parser);
  return parsePatrolOptions(parser.parse(arguments));
}

/// A transport that must never be used.
final class _NoNetwork implements LiveHttp {
  @override
  Future<LiveResponse> send(LiveRequest request) => throw StateError('network: ${request.url}');

  @override
  Future<LiveStreamedResponse> open(LiveRequest request) => throw StateError('network: ${request.url}');

  @override
  void close() {}
}

void main() {
  group('arguments', () {
    test('named platforms keep the table order', () {
      expect(_parse(['douyu', 'bilibili']).targets.map((target) => target.site), ['bilibili', 'douyu']);
    });

    test('--domestic and --all select the 4 retained platforms; --overseas is empty', () {
      expect(_parse(['--domestic']).targets, hasLength(4));
      expect(() => _parse(['--overseas']), throwsFormatException);
      expect(_parse(['--all']).targets, hasLength(4));
      expect(_parse(['--domestic']).targets.every((target) => !target.overseas), isTrue);
    });

    test('options are read', () {
      final options = _parse([
        'huya',
        '--proxy',
        '127.0.0.1:7890',
        '--danmaku',
        '60',
        '--out',
        'a.md',
        '--json',
        'a.json',
      ]);
      expect(options.proxy, const HttpProxyRoute('127.0.0.1', 7890));
      expect(options.danmakuSeconds, 60);
      expect(options.out, 'a.md');
      expect(options.json, 'a.json');
    });

    test('bad arguments are refused', () {
      expect(() => _parse([]), throwsFormatException);
      expect(() => _parse(['nosuch']), throwsFormatException);
      expect(() => _parse(['huya', '--danmaku', '-1']), throwsFormatException);
      expect(() => _parse(['huya', '--proxy', 'localhost']), throwsFormatException);
      expect(() => _parse(['huya', '--proxy', 'localhost:99999']), throwsFormatException);
    });

    test('the command turns bad arguments into a usage error (exit 64)', () async {
      final runner = CommandRunner<int>('live_cli', 'test')..addCommand(PatrolCommand());
      await expectLater(runner.run(['patrol']), throwsA(isA<UsageException>()));
      await expectLater(runner.run(['patrol', 'nosuch']), throwsA(isA<UsageException>()));
    });
  });

  test('the table has the 4 retained TV platforms of SiteIds, and a factory for each', () {
    expect(patrolTargets.map((target) => target.site), SiteIds.supported);
    expect(siteFactories().keys.toSet(), patrolTargets.map((target) => target.site).toSet());
  });

  test('domestic platforms are direct and overseas ones use the proxy', () {
    final policy = patrolProxyPolicy(overseas: ['twitch'], overseasProxy: const HttpProxyRoute('127.0.0.1', 7890));
    final url = Uri.parse('https://example.com/');
    expect(policy.routeFor('bilibili', url), const DirectRoute());
    expect(policy.routeFor('twitch', url), const HttpProxyRoute('127.0.0.1', 7890));
  });

  group('runPatrol', () {
    test('a failure of a domestic platform makes the report fail (exit 1)', () async {
      final site = FakeSite()..recommend = {1: <LiveRoom>[]};
      final report = await runPatrol(
        _parse(['bilibili']),
        factories: {'bilibili': (_, _) => site},
        httpFor: (_) => _NoNetwork(),
      );
      expect(report.sites.single.network, '直连');
      expect(report.hasFailure, isTrue);
    });
  });
}
