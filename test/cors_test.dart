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
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'package:webdev_proxy/src/cors_middleware.dart';
import 'package:webdev_proxy/src/serve_command.dart';
import 'package:webdev_proxy/src/webdev_proxy_server.dart';

const _pageOrigin = 'http://localhost:8080';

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
        'http://wdesk.localhost:8080',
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

    test('adds only Vary to a response for a request with no Origin', () async {
      final response = await _send(_ok, _request(origin: null));
      expect(response.statusCode, 200);
      _expectNoCorsHeaders(response);
      expect(response.headers['vary'], 'Origin');
    });

    group('with allowedOrigins', () {
      const extraOrigin = 'https://dev.example.com:8443';

      test('allows each exact origin', () async {
        final response = await _send(_ok, _request(origin: extraOrigin),
            allowedOrigins: [extraOrigin]);
        _expectCorsHeaders(response, extraOrigin);
      });

      test('does not allow the same host on another port', () async {
        final response = await _send(
            _ok, _request(origin: 'https://dev.example.com:8444'),
            allowedOrigins: [extraOrigin]);
        _expectNoCorsHeaders(response);
      });

      test('still allows loopback origins', () async {
        final response =
            await _send(_ok, _request(), allowedOrigins: [extraOrigin]);
        _expectCorsHeaders(response, _pageOrigin);
      });
    });
  });

  group('parseCorsOrigin', () {
    test('returns an origin', () {
      expect(parseCorsOrigin('https://dev.example.com:8443'),
          'https://dev.example.com:8443');
    });

    test('makes the scheme and host lowercase and removes a default port', () {
      expect(parseCorsOrigin('HTTPS://Dev.Example.com:443'),
          'https://dev.example.com');
    });

    test('keeps the brackets of an IPv6 host', () {
      expect(parseCorsOrigin('http://[fd00::1]:8080'), 'http://[fd00::1]:8080');
    });

    for (final value in [
      '',
      '*',
      'null',
      'dev.example.com',
      'dev.example.com:8443',
      'ftp://dev.example.com',
      'https://',
      'https://dev.example.com/',
      'https://dev.example.com/app',
      'https://dev.example.com?a=1',
      'https://dev.example.com#a',
      'https://user@dev.example.com',
    ]) {
      test('throws a FormatException for "$value"', () {
        expect(() => parseCorsOrigin(value), throwsFormatException);
      });
    }
  });

  group('serve command', () {
    test('turns CORS off by default', () {
      final results = ServeCommand().argParser.parse([]);
      expect(results[ServeCommand.corsFlag], isFalse);
      expect(results[ServeCommand.corsOriginOption], isEmpty);
    });

    test('lists the CORS options in its usage', () {
      expect(ServeCommand().argParser.usage,
          allOf(contains('--[no-]cors'), contains('--cors-origin=<origin>')));
    });

    test('accepts more than one --cors-origin', () {
      final results = ServeCommand().argParser.parse([
        '--cors',
        '--cors-origin',
        'https://a.example.com',
        '--cors-origin=https://b.example.com',
      ]);
      expect(results[ServeCommand.corsOriginOption],
          ['https://a.example.com', 'https://b.example.com']);
    });

    test('rejects --cors-origin without --cors', () {
      expect(
          _runServe(['--cors-origin', 'https://dev.example.com']),
          throwsA(isA<UsageException>().having(
              (e) => e.message, 'message', contains('requires --cors'))));
    });

    test('rejects a --cors-origin that is not an origin', () {
      expect(
          _runServe(['--cors', '--cors-origin', 'https://dev.example.com/app']),
          throwsA(isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains(
                  'Invalid --cors-origin "https://dev.example.com/app"'))));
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
            {Iterable<String> corsOrigins = const [],
            bool rewrite404s = false}) =>
        WebdevProxyServer.start(
            dir: 'web',
            hostname: 'localhost',
            portToProxy: upstream.port,
            rewrite404s: rewrite404s,
            cors: true,
            corsOrigins: corsOrigins);

    Future<http.Response> get(String path, {String origin = _pageOrigin}) =>
        http.get(Uri.parse('http://localhost:${proxy.port}$path'),
            headers: {'origin': origin});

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

    test('allows corsOrigins and no other origin', () async {
      proxy = await startCorsProxy(corsOrigins: ['https://dev.example.com']);

      final allowed =
          await get('/main.dart.js', origin: 'https://dev.example.com');
      expect(
          allowed.headers,
          containsPair(
              'access-control-allow-origin', 'https://dev.example.com'));

      final other =
          await get('/main.dart.js', origin: 'https://other.example.com');
      expect(other.statusCode, 200);
      expect(other.headers, isNot(contains('access-control-allow-origin')));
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

Future<shelf.Response> _send(shelf.Handler innerHandler, shelf.Request request,
        {Iterable<String> allowedOrigins = const []}) async =>
    corsMiddleware(allowedOrigins: allowedOrigins)(innerHandler)(request);

shelf.Response _ok(shelf.Request request) => shelf.Response.ok('body');

Future<int?> _runServe(List<String> args) =>
    (CommandRunner<int>('webdev_proxy', 'Test runner.')
          ..addCommand(ServeCommand()))
        .run(['serve', ...args]);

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
