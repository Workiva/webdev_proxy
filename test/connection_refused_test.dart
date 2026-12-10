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

import 'package:http/http.dart' as http;
import 'package:http_multi_server/http_multi_server.dart';
import 'package:io/ansi.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

import 'package:webdev_proxy/src/connection_refused_middleware.dart';
import 'package:webdev_proxy/src/logging.dart';
import 'package:webdev_proxy/src/webdev_proxy_server.dart';

const _pageOrigin = 'http://localhost:8080';

const _unavailableBody =
    'webdev serve is not accepting connections yet. Try again in a moment.\n';

void main() {
  late List<LogRecord> records;

  setUp(() {
    records = [];
    final subscription = log.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
  });

  group('connectionRefusedMiddleware', () {
    final serverUri = Uri.parse('http://localhost:42263');
    late SocketException refused;

    setUpAll(() async {
      refused = await _refusedConnectionError();
    });

    test('answers 503 with a plain-text body for a refused connection',
        () async {
      final response = await connectionRefusedMiddleware(serverUri)(
          (_) => throw refused)(_request());
      expect(response.statusCode, 503);
      expect(response.headers,
          containsPair('content-type', 'text/plain; charset=utf-8'));
      expect(await response.readAsString(), _unavailableBody);
    });

    // The message of a refused connection differs by platform, so only the
    // errno decides.
    for (final errorCode in [111, 61, 1225, 10061]) {
      test('answers 503 for a plain SocketException with errno $errorCode',
          () async {
        final error =
            SocketException('message', osError: OSError('message', errorCode));
        final response = await connectionRefusedMiddleware(serverUri)(
            (_) => throw error)(_request());
        expect(response.statusCode, 503);
      });
    }

    test('logs one warning until the handler returns a response again',
        () async {
      var webdevUp = false;
      final handler = connectionRefusedMiddleware(serverUri)(
          (_) => webdevUp ? shelf.Response.ok('manifest') : throw refused);
      Future<int> statusCode() async => (await handler(_request())).statusCode;

      expect([await statusCode(), await statusCode(), await statusCode()],
          [503, 503, 503]);
      expect(records, hasLength(1));
      expect(records.single.level, Level.WARNING);
      expect(
          records.single.message,
          'GET /manifest.yaml: webdev serve at http://localhost:42263 '
          'refused the connection. Answering 503 until it accepts '
          'connections.');

      webdevUp = true;
      expect(await statusCode(), 200);
      webdevUp = false;
      expect([await statusCode(), await statusCode()], [503, 503]);
      expect(records, hasLength(2));
    });

    test('rethrows an error that is not a refused connection', () async {
      for (final error in <Object>[
        StateError('webdev is down'),
        SocketException('Connection reset by peer',
            osError: OSError('Connection reset by peer', 104)),
        http.ClientException('Invalid response line'),
        const shelf.HijackException(),
      ]) {
        await expectLater(
            () => connectionRefusedMiddleware(serverUri)((_) => throw error)(
                _request()),
            throwsA(same(error)));
      }
      expect(records, isEmpty);
    });
  });

  group('WebdevProxyServer', () {
    late int webdevPort;
    late _StderrCapture shelfStderr;
    late WebdevProxyServer proxy;

    setUp(() async {
      webdevPort = await _closedPort();
      shelfStderr = _StderrCapture();
    });

    tearDown(() async {
      await proxy.close();
    });

    // Sends shelf's own error output to [shelfStderr], and drops the log
    // records that the start of the proxy adds.
    Future<void> startProxy(
        {bool cors = false, bool rewrite404s = false}) async {
      proxy = await IOOverrides.runZoned(
          () => WebdevProxyServer.start(
              dir: 'web',
              hostname: 'localhost',
              portToProxy: webdevPort,
              rewrite404s: rewrite404s,
              cors: cors),
          stderr: () => shelfStderr);
      records.clear();
    }

    Future<http.Response> get({String? origin}) =>
        http.get(Uri.parse('http://localhost:${proxy.port}/manifest.yaml'),
            headers: {if (origin != null) 'origin': origin});

    for (final rewrite404s in [false, true]) {
      test(
          'answers 503 with a plain-text body while webdev refuses '
          'connections, with rewrite404s: $rewrite404s', () async {
        await startProxy(rewrite404s: rewrite404s);
        final response = await get();
        expect(response.statusCode, 503);
        expect(response.headers['content-type'], 'text/plain; charset=utf-8');
        expect(response.body, _unavailableBody);
      });
    }

    test('answers 503 to the SSE GET and POST while webdev refuses connections',
        () async {
      await startProxy();
      final sseUri = Uri.parse(
          'http://localhost:${proxy.port}/\$sseHandler?sseClientId=1');
      final sseGet = http.Request('GET', sseUri)
        ..headers['accept'] = 'text/event-stream';
      final statusCodes = [
        (await http.Response.fromStream(await sseGet.send())).statusCode,
        (await http.post(sseUri, body: '"message"')).statusCode,
      ];
      expect(shelfStderr.text, isEmpty);
      expect(records.map((record) => record.level), [Level.WARNING]);
      expect(statusCodes, [503, 503]);
    });

    for (final origin in [null, _pageOrigin]) {
      test(
          'logs one line for many refused requests, with Origin '
          '${origin ?? '(none)'}', () async {
        await startProxy(cors: origin != null);
        final statusCodes = [
          for (var i = 0; i < 5; i++) (await get(origin: origin)).statusCode
        ];
        expect(shelfStderr.text, isEmpty);
        expect(records, hasLength(1));
        final record = records.single;
        expect(record.level, Level.WARNING);
        expect(
            record.message,
            'GET /manifest.yaml: webdev serve at http://localhost:$webdevPort '
            'refused the connection. Answering 503 until it accepts '
            'connections.');
        expect(record.error, isNull);
        expect(record.stackTrace, isNull);
        expect(overrideAnsiOutput(false, () => colorLog(record).toString()),
            '[WARNING] ${record.message}\n');
        expect(statusCodes, everyElement(503));
      });
    }

    test('logs again if webdev refuses a connection after it answered',
        () async {
      await startProxy();
      final statusCodes = [(await get()).statusCode];

      final webdev = await shelf_io.serve(
          (_) =>
              shelf.Response.ok('manifest', headers: {'connection': 'close'}),
          'localhost',
          webdevPort);
      statusCodes.add((await get()).statusCode);
      await webdev.close(force: true);

      statusCodes.add((await get()).statusCode);
      statusCodes.add((await get()).statusCode);
      expect(shelfStderr.text, isEmpty);
      expect(records.map((record) => record.level),
          [Level.WARNING, Level.WARNING]);
      expect(statusCodes, [503, 200, 503, 503]);
    });

    group('for an error that is not a refused connection', () {
      late ServerSocket webdev;

      setUp(() async {
        webdev = await _serveMalformedResponses();
        webdevPort = webdev.port;
      });

      tearDown(() async {
        await webdev.close();
      });

      test('answers 500 and lets shelf log the error as before', () async {
        await startProxy();
        final response = await get();
        expect(response.statusCode, 500);
        expect(response.body, 'Internal Server Error');
        expect(records, isEmpty);
        // package:http 1.1.0 and later add "ClientException: " to the message.
        expect(
            shelfStderr.text,
            allOf(contains('Error thrown by handler.'),
                contains('Invalid response line')));
      });

      test(
          'answers 500 with CORS headers and logs the error as before, with '
          'cors', () async {
        await startProxy(cors: true);
        final response = await get(origin: _pageOrigin);
        expect(response.statusCode, 500);
        expect(response.headers,
            containsPair('access-control-allow-origin', _pageOrigin));
        expect(records, hasLength(1));
        expect(records.single.level, Level.SEVERE);
        expect(records.single.error, isA<http.ClientException>());
        expect(records.single.stackTrace, isNotNull);
        expect(shelfStderr.text, isEmpty);
      });
    });
  });
}

shelf.Request _request() =>
    shelf.Request('GET', Uri.parse('http://localhost:9100/manifest.yaml'));

Future<int> _closedPort() async {
  final server = await HttpMultiServer.loopback(0);
  final port = server.port;
  await server.close();
  return port;
}

/// Returns the error that package:http throws for a request to a closed port.
///
/// package:http 0.13.5 and later throw a [http.ClientException] that
/// implements [SocketException]. 0.13.3 and 0.13.4 throw the
/// [SocketException] itself.
Future<SocketException> _refusedConnectionError() async {
  final port = await _closedPort();
  try {
    await http.get(Uri.parse('http://localhost:$port/manifest.yaml'));
  } on SocketException catch (error) {
    return error;
  }
  throw StateError('Port $port accepted a connection.');
}

/// Starts a server that answers each request with a line that isn't HTTP, so
/// that package:http throws a [http.ClientException] that is not a
/// [SocketException].
Future<ServerSocket> _serveMalformedResponses() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) async {
    await socket.first;
    socket.write('not HTTP\r\n\r\n');
    await socket.close();
  });
  return server;
}

/// Collects what shelf writes to `stderr` for an error that a handler throws.
class _StderrCapture implements Stdout {
  final _buffer = StringBuffer();

  String get text => _buffer.toString();

  @override
  void writeln([Object? object = '']) => _buffer.writeln(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
