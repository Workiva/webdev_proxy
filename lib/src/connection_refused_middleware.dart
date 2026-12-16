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

import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;

import 'package:webdev_proxy/src/logging.dart';

// ECONNREFUSED on Linux (111) and macOS (61). On Windows, dart:io reports
// ERROR_CONNECTION_REFUSED (1225) or WSAECONNREFUSED (10061).
const _connectionRefusedErrorCodes = {111, 61, 1225, 10061};

/// Returns middleware that answers 503 while `webdev serve` at [serverUri]
/// refuses connections, for example while it starts.
///
/// Logs one warning per run of refused requests. Other errors pass through.
shelf.Middleware connectionRefusedMiddleware(Uri serverUri) {
  return (innerHandler) {
    var warningLogged = false;
    return (request) async {
      try {
        final response = await innerHandler(request);
        warningLogged = false;
        return response;
      } on SocketException catch (error) {
        if (!_connectionRefusedErrorCodes.contains(error.osError?.errorCode)) {
          rethrow;
        }
        if (!warningLogged) {
          warningLogged = true;
          log.warning('${request.method} ${request.requestedUri.path}: '
              'webdev serve at $serverUri refused the connection. '
              'Answering 503 until it accepts connections.');
        }
        return shelf.Response(503,
            body: 'webdev serve is not accepting connections yet. '
                'Try again in a moment.\n',
            headers: {'content-type': 'text/plain; charset=utf-8'});
      }
    };
  };
}
