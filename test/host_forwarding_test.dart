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
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'package:webdev_proxy/src/webdev_proxy_server.dart';

const _extraOrigin = 'https://app.example.com';

void main() {
  late HttpServer upstream;
  late WebdevProxyServer proxy;
  final upstreamHosts = <String?>[];
  final upstreamOrigins = <String?>[];
  final upstreamClientHostHeaders = <String?>[];

  late StreamController<List<int>> upstreamEvents;
  var upstreamEventStreamType = 'text/event-stream';

  setUp(() async {
    upstreamHosts.clear();
    upstreamOrigins.clear();
    upstreamClientHostHeaders.clear();
    upstreamEvents = StreamController();
    upstreamEventStreamType = 'text/event-stream';
    // Like the dwds injector, which builds `$dwdsDevHandlerPath` from the
    // authority of the bootstrap script request.
    upstream = await shelf_io.serve((request) {
      upstreamHosts.add(request.headers['host']);
      upstreamOrigins.add(request.headers['origin']);
      upstreamClientHostHeaders
          .add(request.headers['x-webdev-proxy-client-host']);
      if (request.url.path == 'missing.js') {
        return shelf.Response.notFound('Not Found');
      }
      if (request.url.path == r'$dwdsSseHandler') {
        upstreamEvents.add(utf8.encode('data: first\n\n'));
        return shelf.Response.ok(upstreamEvents.stream,
            headers: {'content-type': upstreamEventStreamType},
            context: {'shelf.io.buffer_output': false});
      }
      return shelf.Response.ok(
          'http://${request.requestedUri.authority}/\$dwdsSseHandler');
    }, 'localhost', 0);
  });

  tearDown(() async {
    unawaited(upstreamEvents.close());
    await proxy.close();
    await upstream.close(force: true);
  });

  Future<WebdevProxyServer> startProxy(
          {bool rewrite404s = false,
          Iterable<String> corsOrigins = const []}) =>
      WebdevProxyServer.start(
          dir: 'web',
          hostname: 'localhost',
          portToProxy: upstream.port,
          rewrite404s: rewrite404s,
          corsOrigins: corsOrigins);

  Future<http.Response> get(String path,
      {String? host, Map<String, String> headers = const {}}) async {
    final request =
        http.Request('GET', Uri.parse('http://localhost:${proxy.port}$path'))
          ..headers.addAll({if (host != null) 'host': host, ...headers});
    return http.Response.fromStream(await request.send());
  }

  test('forwards the Host that the client sent', () async {
    proxy = await startProxy();

    final response = await get('/main.dart.bootstrap.js');
    expect(response.statusCode, 200);
    expect(response.body, 'http://localhost:${proxy.port}/\$dwdsSseHandler');
    expect(upstreamHosts, ['localhost:${proxy.port}']);
  });

  test('forwards an IP address Host', () async {
    proxy = await startProxy();

    final response =
        await get('/main.dart.bootstrap.js', host: '127.0.0.1:${proxy.port}');
    expect(response.body, 'http://127.0.0.1:${proxy.port}/\$dwdsSseHandler');
    expect(upstreamHosts, ['127.0.0.1:${proxy.port}']);
  });

  Future<void> expectFirstEvent(
      {Iterable<String> corsOrigins = const []}) async {
    proxy = await startProxy(corsOrigins: corsOrigins);
    final request = http.Request(
        'GET', Uri.parse('http://localhost:${proxy.port}/\$dwdsSseHandler'))
      ..headers.addAll({
        'accept': 'text/event-stream',
        if (corsOrigins.isNotEmpty) 'origin': _extraOrigin,
      });
    final client = http.Client();
    addTearDown(client.close);
    final response = await client.send(request);
    expect(response.statusCode, 200);
    final firstChunk = await response.stream
        .transform(utf8.decoder)
        .first
        .timeout(const Duration(seconds: 5));
    expect(firstChunk, 'data: first\n\n');
  }

  test('delivers an event-stream event while the upstream stream stays open',
      () => expectFirstEvent());

  test(
      'delivers an event-stream event while the upstream stream stays open, '
      'with --cors-origin',
      () => expectFirstEvent(corsOrigins: [_extraOrigin]));

  test('matches the event-stream media type in any case, with parameters', () {
    upstreamEventStreamType = 'Text/Event-Stream; charset=utf-8';
    return expectFirstEvent();
  });

  test('forwards an IPv6 address Host', () async {
    proxy = await startProxy();

    final response =
        await get('/main.dart.bootstrap.js', host: '[::1]:${proxy.port}');
    expect(response.body, 'http://[::1]:${proxy.port}/\$dwdsSseHandler');
    expect(upstreamHosts, ['[::1]:${proxy.port}']);
  });

  test('forwards the Host for the index that replaces a 404', () async {
    proxy = await startProxy(rewrite404s: true);

    final response = await get('/missing.js');
    expect(response.statusCode, 200);
    expect(
        upstreamHosts, ['localhost:${proxy.port}', 'localhost:${proxy.port}']);
  });

  test('forwards the Host of a --cors-origin request without its Origin',
      () async {
    proxy = await startProxy(corsOrigins: [_extraOrigin]);

    final response =
        await get('/main.dart.bootstrap.js', headers: {'origin': _extraOrigin});
    expect(response.statusCode, 200);
    expect(response.headers,
        containsPair('access-control-allow-origin', _extraOrigin));
    expect(response.body, 'http://localhost:${proxy.port}/\$dwdsSseHandler');
    expect(upstreamHosts, ['localhost:${proxy.port}']);
    expect(upstreamOrigins, [null]);
  });

  test('does not let the client set the Host through the internal header',
      () async {
    proxy = await startProxy();

    await get('/main.dart.bootstrap.js',
        headers: {'x-webdev-proxy-client-host': 'attacker.example'});
    expect(upstreamHosts, ['localhost:${proxy.port}']);
    expect(upstreamClientHostHeaders, [null]);
  });
}
