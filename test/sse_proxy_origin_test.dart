@TestOn('vm')
import 'dart:io';

import 'package:shelf/shelf_io.dart' as io;
import 'package:sse/server/sse_handler.dart';
import 'package:test/test.dart';

import 'package:webdev_proxy/src/sse_proxy_handler.dart';

void main() {
  const ssePath = r'/$sseHandler';

  late HttpServer proxy;
  late HttpServer server;
  late HttpClient client;

  setUp(() async {
    server =
        await io.serve(SseHandler(Uri.parse(ssePath)).handler, 'localhost', 0);
    final proxySse = SseProxyHandler(Uri.parse(ssePath),
        Uri.parse('http://localhost:${server.port}$ssePath'));
    proxy = await io.serve(proxySse.handler, 'localhost', 0);
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await proxy.close(force: true);
    await server.close(force: true);
  });

  Uri sseUri([String query = 'sseClientId=test']) =>
      Uri.parse('http://localhost:${proxy.port}$ssePath?$query');

  Future<HttpClientResponse> openStream({String? origin, String? host}) async {
    final request = await client.getUrl(sseUri());
    request.headers.set('accept', 'text/event-stream');
    if (origin != null) request.headers.set('origin', origin);
    if (host != null) request.headers.set('host', host);
    return request.close();
  }

  test('rejects the stream for another website', () async {
    final response = await openStream(origin: 'https://evil.example');
    expect(response.statusCode, 403);
    expect(response.headers.value('access-control-allow-origin'), isNull);
    await response.drain<void>();
  });

  test('rejects the stream for an opaque origin', () async {
    final response = await openStream(origin: 'null');
    expect(response.statusCode, 403);
    await response.drain<void>();
  });

  test('rejects a message from another website', () async {
    final request = await client.postUrl(sseUri('sseClientId=test&messageId=0'))
      ..headers.set('origin', 'https://evil.example')
      ..headers.contentType = ContentType.text
      ..write('"hello"');
    final response = await request.close();
    expect(response.statusCode, 403);
    await response.drain<void>();
  });

  for (final origin in [
    'http://localhost:1234',
    'https://127.0.0.1',
    'http://[::1]:8080',
  ]) {
    test('allows the stream for loopback origin $origin', () async {
      final response = await openStream(origin: origin);
      expect(response.statusCode, 200);
      expect(response.headers.value('access-control-allow-origin'), origin);
      expect(
          response.headers.value('access-control-allow-credentials'), 'true');
    });
  }

  test('allows the stream for the proxy\'s own origin', () async {
    final response = await openStream(
        origin: 'http://dev.example.test:4000', host: 'dev.example.test:4000');
    expect(response.statusCode, 200);
    expect(response.headers.value('access-control-allow-origin'),
        'http://dev.example.test:4000');
  });

  test('allows the stream without an origin and adds no CORS headers',
      () async {
    final response = await openStream();
    expect(response.statusCode, 200);
    expect(response.headers.value('access-control-allow-origin'), isNull);
    expect(response.headers.value('access-control-allow-credentials'), isNull);
  });
}
