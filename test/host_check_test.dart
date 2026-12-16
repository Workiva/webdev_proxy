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

import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'package:webdev_proxy/src/host_check_middleware.dart';
import 'package:webdev_proxy/src/webdev_proxy_server.dart';

void main() {
  group('hostCheckMiddleware', () {
    group('with hostname localhost', () {
      for (final host in [
        'localhost',
        'localhost:8080',
        'LOCALHOST:8080',
        '127.0.0.1:8080',
        '[::1]:8080',
        '192.168.1.20:8080',
      ]) {
        test('allows Host $host', () async {
          final response = await _send('localhost', host);
          expect(response.statusCode, 200);
          expect(await response.readAsString(), 'body');
        });
      }

      for (final host in [
        'attacker.example',
        'attacker.example:8080',
        'app.localhost:8080',
        '',
      ]) {
        test('rejects Host "$host"', () async {
          final response = await _send('localhost', host);
          expect(response.statusCode, 403);
          expect(await response.readAsString(), 'Forbidden');
        });
      }

      test('rejects a request without a Host header', () async {
        final response = await _send('localhost', null);
        expect(response.statusCode, 403);
      });
    });

    test('allows the configured hostname', () async {
      final response = await _send('dev.example', 'dev.example:8080');
      expect(response.statusCode, 200);
    });

    for (final hostname in ['any', '0.0.0.0', '::']) {
      test('allows every host for hostname $hostname', () async {
        final response = await _send(hostname, 'attacker.example:8080');
        expect(response.statusCode, 200);
      });
    }
  });

  group('WebdevProxyServer', () {
    late HttpServer upstream;
    late WebdevProxyServer proxy;
    late HttpClient client;

    setUp(() async {
      upstream = await shelf_io.serve(
          (request) => shelf.Response.ok(request.headers['host']),
          'localhost',
          0);
      proxy = await WebdevProxyServer.start(
          dir: 'web', hostname: 'localhost', portToProxy: upstream.port);
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await proxy.close();
      await upstream.close(force: true);
    });

    Future<(int, String)> get(String host) async {
      final request =
          await client.get('localhost', proxy.port, '/main.dart.js');
      request.headers.set(HttpHeaders.hostHeader, host);
      final response = await request.close();
      return (response.statusCode, await utf8.decodeStream(response));
    }

    test('proxies a request for localhost', () async {
      final (status, body) = await get('localhost:${proxy.port}');
      expect(status, 200);
      expect(body, 'localhost:${proxy.port}');
    });

    test('rejects a request for another host', () async {
      final (status, body) = await get('attacker.example:${proxy.port}');
      expect(status, 403);
      expect(body, 'Forbidden');
    });
  });

  group('WebdevProxyServer with cors', () {
    const origin = 'http://localhost:3000';
    late HttpServer upstream;
    late WebdevProxyServer proxy;
    late HttpClient client;

    setUp(() async {
      upstream = await shelf_io.serve(
          (request) => shelf.Response.ok('upstream'), 'localhost', 0);
      proxy = await WebdevProxyServer.start(
          dir: 'web',
          hostname: 'localhost',
          portToProxy: upstream.port,
          cors: true);
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await proxy.close();
      await upstream.close(force: true);
    });

    Future<HttpClientResponse> send(String method, String host,
        {Map<String, String> headers = const {}}) async {
      final request =
          await client.open(method, 'localhost', proxy.port, '/main.dart.js');
      request.headers.set(HttpHeaders.hostHeader, host);
      request.headers.set('origin', origin);
      headers.forEach(request.headers.set);
      return await request.close();
    }

    test('adds CORS headers for an allowed origin and host', () async {
      final response = await send('GET', 'localhost:${proxy.port}');
      expect(response.statusCode, 200);
      expect(response.headers.value('access-control-allow-origin'), origin);
      await response.drain<void>();
    });

    test('rejects an allowed origin with another host, without CORS headers',
        () async {
      final response = await send('GET', 'attacker.example:${proxy.port}');
      expect(response.statusCode, 403);
      expect(response.headers.value('access-control-allow-origin'), isNull);
      await response.drain<void>();
    });

    test('rejects a preflight request with another host', () async {
      final response = await send('OPTIONS', 'attacker.example:${proxy.port}',
          headers: {'access-control-request-method': 'GET'});
      expect(response.statusCode, 403);
      expect(response.headers.value('access-control-allow-origin'), isNull);
      await response.drain<void>();
    });
  });

  group('WebdevProxyServer with corsOrigins', () {
    const origin = 'https://app.example.com';
    late HttpServer upstream;
    late WebdevProxyServer proxy;
    late HttpClient client;
    late List<Map<String, String>> upstreamRequests;

    setUp(() async {
      upstreamRequests = [];
      upstream = await shelf_io.serve((request) {
        upstreamRequests.add(request.headers);
        return shelf.Response.ok('upstream');
      }, 'localhost', 0);
      proxy = await WebdevProxyServer.start(
          dir: 'web',
          hostname: 'localhost',
          portToProxy: upstream.port,
          corsOrigins: [origin]);
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await proxy.close();
      await upstream.close(force: true);
    });

    Future<HttpClientResponse> get(String host) async {
      final request =
          await client.get('localhost', proxy.port, '/main.dart.js');
      request.headers.set(HttpHeaders.hostHeader, host);
      request.headers.set('origin', origin);
      return await request.close();
    }

    test('serves a named origin with a loopback host', () async {
      final response = await get('localhost:${proxy.port}');
      expect(response.statusCode, 200);
      expect(response.headers.value('access-control-allow-origin'), origin);
      await response.drain<void>();
      expect(upstreamRequests.single['host'], 'localhost:${proxy.port}');
      expect(upstreamRequests.single, isNot(contains('origin')));
    });

    test('rejects a named origin with another host, without CORS headers',
        () async {
      final response = await get('attacker.example:${proxy.port}');
      expect(response.statusCode, 403);
      expect(response.headers.value('access-control-allow-origin'), isNull);
      await response.drain<void>();
      expect(upstreamRequests, isEmpty);
    });
  });
}

Future<shelf.Response> _send(String hostname, String? host) async {
  final request = shelf.Request('GET', Uri.parse('http://localhost:8080/'),
      headers: {if (host != null) 'host': host});
  return await hostCheckMiddleware(hostname)((_) => shelf.Response.ok('body'))(
      request);
}
