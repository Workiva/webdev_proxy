// Copyright 2026 Workiva Inc.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

@TestOn('vm')
library;

import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:http/http.dart' as http;
import 'package:http_multi_server/http_multi_server.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'package:webdev_proxy/src/cors_middleware.dart';
import 'package:webdev_proxy/src/serve_command.dart';
import 'package:webdev_proxy/src/webdev_proxy_server.dart';

const _pageOrigin = 'http://localhost:8080';
const _extraOrigin = 'https://app.example.com';

const _corsHeaderNames = [
  'access-control-allow-origin',
  'access-control-allow-credentials',
  'access-control-allow-methods',
  'access-control-allow-headers',
  'access-control-max-age',
  'access-control-allow-private-network',
];

void main() {
  group('corsMiddleware', () {
    group('for a request from an allowed origin', () {
      for (final origin in [
        'http://localhost',
        'http://localhost:8080',
        'https://localhost:8443',
        'http://127.0.0.1:8080',
        'http://[::1]:8080',
      ]) {
        test('adds CORS headers for $origin', () async {
          final response = await _send(_ok, _request(origin: origin));
          expect(response.statusCode, 200);
          _expectCorsHeaders(response, origin);
          expect(response.headers['vary'], 'Origin');
          expect(await response.readAsString(), 'body');
        });
      }

      test('adds CORS headers to a 404 response', () async {
        final response = await _send(
            (_) => shelf.Response.notFound('Not Found'), _request());
        expect(response.statusCode, 404);
        _expectCorsHeaders(response, _pageOrigin);
      });

      test('adds CORS headers to a 500 response', () async {
        final response = await _send(
            (_) => shelf.Response.internalServerError(), _request());
        expect(response.statusCode, 500);
        _expectCorsHeaders(response, _pageOrigin);
      });

      test('returns a 500 response with CORS headers if the handler throws',
          () async {
        final response =
            await _send((_) => throw StateError('webdev is down'), _request());
        expect(response.statusCode, 500);
        _expectCorsHeaders(response, _pageOrigin);
      });

      test('lets a HijackException through', () {
        final request = shelf.Request(
            'GET', Uri.parse(r'http://localhost:9100/$sseHandler'),
            headers: {'origin': _pageOrigin}, onHijack: (_) {});
        expect(_send((request) => request.hijack((_) {}), request),
            throwsA(isA<shelf.HijackException>()));
      });

      test('replaces CORS headers from the handler', () async {
        final response = await _send(
            (_) => shelf.Response.ok('',
                headers: {'Access-Control-Allow-Origin': '*'}),
            _request());
        expect(
            response.headersAll['access-control-allow-origin'], [_pageOrigin]);
      });

      test('keeps the Vary header of the handler and adds Origin once',
          () async {
        Future<String?> varyFor(String vary) async => (await _send(
                (_) => shelf.Response.ok('', headers: {'Vary': vary}),
                _request()))
            .headers['vary'];

        expect(await varyFor('Accept-Encoding'), 'Accept-Encoding, Origin');
        expect(await varyFor('accept-encoding, origin'),
            'accept-encoding, origin');
        expect(await varyFor('*'), '*');
      });

      test('sends an OPTIONS request that is not a preflight to the handler',
          () async {
        var handlerCalls = 0;
        final response = await _send((_) {
          handlerCalls++;
          return shelf.Response.ok('options');
        }, _request(method: 'OPTIONS'));
        expect(handlerCalls, 1);
        expect(response.statusCode, 200);
        _expectCorsHeaders(response, _pageOrigin);
      });
    });

    group('for a preflight request from an allowed origin', () {
      test('returns 204 with the preflight headers', () async {
        var handlerCalls = 0;
        final response = await _send((_) {
          handlerCalls++;
          return shelf.Response.ok('manifest');
        },
            _request(method: 'OPTIONS', headers: {
              'access-control-request-method': 'GET',
              'access-control-request-headers': 'x-requested-with, x-custom',
            }));
        expect(handlerCalls, 0);
        expect(response.statusCode, 204);
        expect(
            response.headers,
            allOf(
              containsPair('access-control-allow-origin', _pageOrigin),
              containsPair('access-control-allow-credentials', 'true'),
              containsPair(
                  'access-control-allow-methods', 'GET, HEAD, POST, OPTIONS'),
              containsPair(
                  'access-control-allow-headers', 'x-requested-with, x-custom'),
              containsPair('access-control-max-age', '600'),
              containsPair('vary', 'Origin'),
              isNot(contains('access-control-allow-private-network')),
            ));
        expect(await response.readAsString(), isEmpty);
      });

      test('omits Access-Control-Allow-Headers if no headers are requested',
          () async {
        final response = await _send(
            _ok,
            _request(
                method: 'OPTIONS',
                headers: {'access-control-request-method': 'GET'}));
        expect(response.statusCode, 204);
        expect(
            response.headers, isNot(contains('access-control-allow-headers')));
      });

      test('allows private network access if the preflight asks for it',
          () async {
        final response = await _send(
            _ok,
            _request(method: 'OPTIONS', headers: {
              'access-control-request-method': 'GET',
              'access-control-request-private-network': 'true',
            }));
        expect(response.statusCode, 204);
        expect(response.headers,
            containsPair('access-control-allow-private-network', 'true'));
      });
    });

    group('for a request from another origin', () {
      for (final origin in [
        'http://example.com',
        'http://localhost.example.com',
        'http://localhost:8080.example.com',
        'http://evillocalhost',
        'http://LOCALHOST:8080',
        'http://localhost:8080/',
        'http://app.localhost:8080',
        'http://evil.com/.localhost',
        'http://127.0.0.2:8080',
        'ws://localhost:8080',
        'null',
      ]) {
        test('adds no CORS headers for $origin', () async {
          final response = await _send(_ok, _request(origin: origin));
          expect(response.statusCode, 200);
          _expectNoCorsHeaders(response);
          expect(response.headers['vary'], 'Origin');
        });
      }

      test('sends a preflight request to the handler', () async {
        var handlerCalls = 0;
        final response = await _send((_) {
          handlerCalls++;
          return shelf.Response.ok('manifest');
        },
            _request(
                origin: 'http://example.com',
                method: 'OPTIONS',
                headers: {'access-control-request-method': 'GET'}));
        expect(handlerCalls, 1);
        expect(response.statusCode, 200);
        _expectNoCorsHeaders(response);
      });

      test('lets an error from the handler through', () {
        expect(
            _send((_) => throw StateError('webdev is down'),
                _request(origin: 'http://example.com')),
            throwsStateError);
      });
    });

    group('with extra origins', () {
      Future<shelf.Response> sendWithExtra(
              shelf.Handler innerHandler, shelf.Request request) async =>
          corsMiddleware(extraOrigins: [_extraOrigin])(innerHandler)(request);

      test('adds CORS headers for an extra origin', () async {
        final response =
            await sendWithExtra(_ok, _request(origin: _extraOrigin));
        expect(response.statusCode, 200);
        _expectCorsHeaders(response, _extraOrigin);
      });

      test('answers a preflight from an extra origin', () async {
        final response = await sendWithExtra(
            _ok,
            _request(
                origin: _extraOrigin,
                method: 'OPTIONS',
                headers: {'access-control-request-method': 'GET'}));
        expect(response.statusCode, 204);
        _expectCorsHeaders(response, _extraOrigin);
      });

      test('removes an extra origin before calling the handler', () async {
        String? forwardedOrigin = 'unset';
        await sendWithExtra((request) {
          forwardedOrigin = request.headers['origin'];
          return shelf.Response.ok('');
        }, _request(origin: _extraOrigin));
        expect(forwardedOrigin, isNull);
      });

      test('keeps a loopback origin when calling the handler', () async {
        String? forwardedOrigin;
        await sendWithExtra((request) {
          forwardedOrigin = request.headers['origin'];
          return shelf.Response.ok('');
        }, _request());
        expect(forwardedOrigin, _pageOrigin);
      });

      for (final origin in [
        'https://app.example.com:443',
        'http://app.example.com',
        'https://app.example.com/',
        'https://other.example.com',
        'https://APP.example.com',
      ]) {
        test('adds no CORS headers and keeps the origin for $origin', () async {
          String? forwardedOrigin;
          final response = await sendWithExtra((request) {
            forwardedOrigin = request.headers['origin'];
            return shelf.Response.ok('');
          }, _request(origin: origin));
          _expectNoCorsHeaders(response);
          expect(forwardedOrigin, origin);
        });
      }
    });

    test('adds only Vary to a response for a request with no Origin', () async {
      final response = await _send(_ok, _request(origin: null));
      expect(response.statusCode, 200);
      _expectNoCorsHeaders(response);
      expect(response.headers['vary'], 'Origin');
    });
  });

  group('serve command', () {
    test('turns CORS off by default', () {
      final results = ServeCommand().argParser.parse([]);
      expect(results[ServeCommand.corsFlag], isFalse);
    });

    test('lists --cors in its usage', () {
      expect(ServeCommand().argParser.usage, contains('--[no-]cors'));
    });

    test('lists --cors-origin in its usage', () {
      expect(ServeCommand().argParser.usage, contains('--cors-origin'));
    });

    test('has no CORS origins by default', () {
      final results = ServeCommand().argParser.parse([]);
      expect(parseCorsOrigins(results, _throwUsage), isEmpty);
    });

    test('reads repeated and comma-separated --cors-origin values', () {
      final results = ServeCommand().argParser.parse([
        '--cors-origin=https://a.example.com',
        '--cors-origin',
        'https://b.example.com:8443,http://c.example.com',
      ]);
      expect(parseCorsOrigins(results, _throwUsage), [
        'https://a.example.com',
        'https://b.example.com:8443',
        'http://c.example.com',
      ]);
    });

    test('accepts --cors-origin together with --cors', () {
      final results = ServeCommand()
          .argParser
          .parse(['--cors', '--cors-origin=https://app.example.com']);
      expect(parseCorsOrigins(results, _throwUsage), [_extraOrigin]);
    });

    test('accepts an IPv6 origin', () {
      final results = ServeCommand()
          .argParser
          .parse(['--cors-origin=http://[fd00::1]:8080']);
      expect(parseCorsOrigins(results, _throwUsage), ['http://[fd00::1]:8080']);
    });

    test('rejects --cors-origin together with --no-cors', () {
      final results = ServeCommand()
          .argParser
          .parse(['--no-cors', '--cors-origin=https://app.example.com']);
      expect(
          () => parseCorsOrigins(results, _throwUsage),
          throwsA(isA<UsageException>().having((e) => e.message, 'message',
              contains("--no-cors can't be combined with --cors-origin"))));
    });

    for (final value in [
      'app.example.com',
      'https://app.example.com/',
      'https://app.example.com/path',
      'https://app.example.com?query',
      'https://app.example.com#fragment',
      'ftp://app.example.com',
      'https://user@app.example.com',
      'https://app.example.com:443',
      'http://app.example.com:80',
      'https://APP.example.com',
      'HTTPS://app.example.com',
      'https://*.example.com',
      'https://*',
      '*',
      'https://app.example.com:',
      'https://app.example.com:0',
      'https://app.example.com:99999',
      'https://app.example.com:abc',
      'https://[::1',
      'https://app.example.com;x',
      'https://app example.com',
      'https://%61pp.example.com',
      '',
    ]) {
      test('rejects --cors-origin="$value"', () {
        final results =
            ServeCommand().argParser.parse(['--cors-origin=$value']);
        expect(() => parseCorsOrigins(results, _throwUsage),
            throwsA(isA<UsageException>()));
      });
    }

    test('names the exact origin to use for a value that is not one', () {
      for (final value in [
        'https://app.example.com:443',
        'https://APP.example.com',
        'https://app.example.com/',
      ]) {
        final results =
            ServeCommand().argParser.parse(['--cors-origin=$value']);
        expect(
            () => parseCorsOrigins(results, _throwUsage),
            throwsA(isA<UsageException>().having((e) => e.message, 'message',
                contains('use the exact origin, https://app.example.com'))));
      }
    });

    test('says that wildcards are not supported', () {
      final results = ServeCommand()
          .argParser
          .parse(['--cors-origin=https://*.example.com']);
      expect(
          () => parseCorsOrigins(results, _throwUsage),
          throwsA(isA<UsageException>()
              .having((e) => e.message, 'message', contains('wildcards'))));
    });
  });

  group('WebdevProxyServer', () {
    late HttpServer upstream;
    late WebdevProxyServer proxy;

    setUp(() async {
      upstream = await shelf_io.serve((request) {
        if (request.url.path == 'missing.js') {
          return shelf.Response.notFound('Not Found');
        }
        return shelf.Response.ok(request.url.path.isEmpty ? 'index' : 'asset');
      }, 'localhost', 0);
    });

    tearDown(() async {
      await proxy.close();
      await upstream.close(force: true);
    });

    Future<WebdevProxyServer> startCorsProxy(
            {int? portToProxy, bool rewrite404s = false}) =>
        WebdevProxyServer.start(
            dir: 'web',
            hostname: 'localhost',
            portToProxy: portToProxy ?? upstream.port,
            rewrite404s: rewrite404s,
            cors: true);

    Future<http.Response> get(String path, {String? origin = _pageOrigin}) =>
        http.get(Uri.parse('http://localhost:${proxy.port}$path'),
            headers: {if (origin != null) 'origin': origin});

    test('adds no CORS headers by default', () async {
      proxy = await WebdevProxyServer.start(
          dir: 'web', hostname: 'localhost', portToProxy: upstream.port);
      final response = await get('/main.dart.js');
      expect(response.statusCode, 200);
      expect(response.headers, isNot(contains('access-control-allow-origin')));
      expect(response.headers, isNot(contains('vary')));
    });

    test('adds CORS headers to proxied responses', () async {
      proxy = await startCorsProxy();

      final asset = await get('/main.dart.js');
      expect(asset.statusCode, 200);
      expect(asset.body, 'asset');
      expect(asset.headers,
          containsPair('access-control-allow-origin', _pageOrigin));
      expect(asset.headers,
          containsPair('access-control-allow-credentials', 'true'));
      expect(asset.headers, containsPair('vary', 'Origin'));

      final missing = await get('/missing.js');
      expect(missing.statusCode, 404);
      expect(missing.headers,
          containsPair('access-control-allow-origin', _pageOrigin));
    });

    test('adds CORS headers to the index that replaces a 404', () async {
      proxy = await startCorsProxy(rewrite404s: true);
      final response = await get('/missing.js');
      expect(response.statusCode, 200);
      expect(response.body, 'index');
      expect(response.headers,
          containsPair('access-control-allow-origin', _pageOrigin));
    });

    test('adds CORS headers for a --cors-origin without --cors', () async {
      String? forwardedOrigin = 'unset';
      await upstream.close(force: true);
      upstream = await shelf_io.serve((request) {
        forwardedOrigin = request.headers['origin'];
        return shelf.Response.ok('asset');
      }, 'localhost', 0);
      proxy = await WebdevProxyServer.start(
          dir: 'web',
          hostname: 'localhost',
          portToProxy: upstream.port,
          rewrite404s: false,
          corsOrigins: [_extraOrigin]);

      final response = await get('/main.dart.js', origin: _extraOrigin);
      expect(response.statusCode, 200);
      expect(response.headers,
          containsPair('access-control-allow-origin', _extraOrigin));
      expect(forwardedOrigin, isNull);

      final loopback = await get('/main.dart.js');
      expect(loopback.headers,
          containsPair('access-control-allow-origin', _pageOrigin));
    });

    group('with an upstream that rejects non-loopback origins', () {
      final upstreamOrigins = <String?>[];

      setUp(() async {
        upstreamOrigins.clear();
        await upstream.close(force: true);
        upstream = await shelf_io.serve((request) {
          final origin = request.headers['origin'];
          upstreamOrigins.add(origin);
          if (origin != null && !loopbackOriginPattern.hasMatch(origin)) {
            return shelf.Response.forbidden('Forbidden');
          }
          return shelf.Response.ok('asset');
        }, 'localhost', 0);
        proxy = await WebdevProxyServer.start(
            dir: 'web',
            hostname: 'localhost',
            portToProxy: upstream.port,
            rewrite404s: false,
            corsOrigins: [_extraOrigin]);
      });

      test('serves a --cors-origin request without its Origin', () async {
        final response = await get('/main.dart.js', origin: _extraOrigin);
        expect(response.statusCode, 200);
        expect(response.body, 'asset');
        expect(response.headers,
            containsPair('access-control-allow-origin', _extraOrigin));
        expect(upstreamOrigins, [null]);
      });

      test('serves a loopback request with its Origin', () async {
        final response = await get('/main.dart.js');
        expect(response.statusCode, 200);
        expect(response.headers,
            containsPair('access-control-allow-origin', _pageOrigin));
        expect(upstreamOrigins, [_pageOrigin]);
      });

      test('forwards another origin, which the upstream rejects', () async {
        const otherOrigin = 'https://other.example.com';
        final response = await get('/main.dart.js', origin: otherOrigin);
        expect(response.statusCode, 403);
        expect(
            response.headers, isNot(contains('access-control-allow-origin')));
        expect(upstreamOrigins, [otherOrigin]);
      });

      test('forwards a preflight from another origin', () async {
        const otherOrigin = 'https://other.example.com';
        final request = http.Request(
            'OPTIONS', Uri.parse('http://localhost:${proxy.port}/main.dart.js'))
          ..headers.addAll({
            'origin': otherOrigin,
            'access-control-request-method': 'GET',
          });
        final response = await http.Response.fromStream(await request.send());
        expect(response.statusCode, 403);
        expect(
            response.headers, isNot(contains('access-control-allow-origin')));
        expect(upstreamOrigins, [otherOrigin]);
      });
    });

    test('answers a preflight request', () async {
      proxy = await startCorsProxy();
      final request = http.Request(
          'OPTIONS', Uri.parse('http://localhost:${proxy.port}/manifest.yaml'))
        ..headers.addAll({
          'origin': _pageOrigin,
          'access-control-request-method': 'GET',
        });
      final response = await http.Response.fromStream(await request.send());
      expect(response.statusCode, 204);
      expect(response.headers,
          containsPair('access-control-allow-origin', _pageOrigin));
      expect(
          response.headers,
          containsPair(
              'access-control-allow-methods', 'GET, HEAD, POST, OPTIONS'));
    });

    test('adds no CORS headers for another origin', () async {
      proxy = await startCorsProxy();
      final response =
          await get('/main.dart.js', origin: 'https://other.example.com');
      expect(response.statusCode, 200);
      expect(response.headers, isNot(contains('access-control-allow-origin')));
      expect(response.headers, containsPair('vary', 'Origin'));
    });

    test(
        'answers 503 if webdev is down, with CORS headers only for an '
        'allowed origin', () async {
      final stoppedServer = await HttpMultiServer.loopback(0);
      final closedPort = stoppedServer.port;
      await stoppedServer.close();
      proxy = await startCorsProxy(portToProxy: closedPort);

      final allowed = await get('/main.dart.js');
      expect(allowed.statusCode, 503);
      expect(allowed.headers,
          containsPair('access-control-allow-origin', _pageOrigin));
      expect(allowed.headers,
          containsPair('access-control-allow-credentials', 'true'));
      expect(allowed.headers, containsPair('vary', 'Origin'));

      final other =
          await get('/main.dart.js', origin: 'http://app.localhost:8080');
      expect(other.statusCode, 503);
      expect(other.headers, isNot(contains('access-control-allow-origin')));
      expect(other.headers, containsPair('vary', 'Origin'));

      final noOrigin = await get('/main.dart.js', origin: null);
      expect(noOrigin.statusCode, 503);
      expect(noOrigin.headers, isNot(contains('access-control-allow-origin')));
      expect(noOrigin.headers, containsPair('vary', 'Origin'));
    });
  });
}

shelf.Request _request({
  String? origin = _pageOrigin,
  String method = 'GET',
  Map<String, String> headers = const {},
}) =>
    shelf.Request(method, Uri.parse('http://localhost:9100/main.dart.js'),
        headers: {if (origin != null) 'origin': origin, ...headers});

Future<shelf.Response> _send(
        shelf.Handler innerHandler, shelf.Request request) async =>
    corsMiddleware()(innerHandler)(request);

shelf.Response _ok(shelf.Request request) => shelf.Response.ok('body');

Never _throwUsage(String message) => throw UsageException(message, '');

void _expectCorsHeaders(shelf.Response response, String origin) {
  expect(response.headers, containsPair('access-control-allow-origin', origin));
  expect(response.headers,
      containsPair('access-control-allow-credentials', 'true'));
  expect(response.headers['vary'], contains('Origin'));
}

void _expectNoCorsHeaders(shelf.Response response) {
  for (final name in _corsHeaderNames) {
    expect(response.headers, isNot(contains(name)));
  }
}
