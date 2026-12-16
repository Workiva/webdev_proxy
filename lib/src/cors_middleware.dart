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

import 'package:shelf/shelf.dart' as shelf;

import 'package:webdev_proxy/src/logging.dart';

/// Matches `localhost`, `127.0.0.1`, and `[::1]` origins on any port.
final loopbackOriginPattern =
    RegExp(r'^https?://(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?$');

/// Matches an `http` or `https` origin with an optional port and no path.
final originPattern = RegExp(r'^https?://[^/?#@\s]+$');

/// Returns middleware that allows CORS requests from loopback origins and
/// from each of [extraOrigins], which must match exactly.
///
/// Responses to an allowed origin, errors included, echo that origin with
/// credentials allowed. Preflights get a 204. Other requests pass through
/// without CORS headers. Every response gets `Vary: Origin`.
///
/// The build daemon behind `webdev serve` rejects requests with a
/// non-loopback `Origin`, so requests from [extraOrigins] reach the inner
/// handler without one.
shelf.Middleware corsMiddleware({Iterable<String> extraOrigins = const []}) {
  final extra = extraOrigins.toSet();
  return (innerHandler) => (request) async {
        final origin = request.headers['origin'];
        if (origin == null ||
            !(loopbackOriginPattern.hasMatch(origin) ||
                extra.contains(origin))) {
          return _addVaryOrigin(await innerHandler(request));
        }
        final isExtra = !loopbackOriginPattern.hasMatch(origin);

        if (request.method == 'OPTIONS' &&
            request.headers.containsKey('access-control-request-method')) {
          return _preflightResponse(request, origin);
        }

        shelf.Response response;
        try {
          response = await innerHandler(
              isExtra ? request.change(headers: {'origin': null}) : request);
        } on shelf.HijackException {
          rethrow;
        } catch (error, stackTrace) {
          log.severe(
              'Error thrown by handler for '
              '${request.method} ${request.requestedUri.path}',
              error,
              stackTrace);
          response = shelf.Response.internalServerError();
        }
        return _addVaryOrigin(response).change(headers: _corsHeaders(origin));
      };
}

Map<String, String> _corsHeaders(String origin) => {
      'access-control-allow-origin': origin,
      'access-control-allow-credentials': 'true',
    };

shelf.Response _preflightResponse(shelf.Request request, String origin) {
  final requestedHeaders = request.headers['access-control-request-headers'];
  final requestsPrivateNetwork =
      request.headers['access-control-request-private-network'] == 'true';
  return shelf.Response(204, headers: {
    ..._corsHeaders(origin),
    'access-control-allow-methods': 'GET, HEAD, POST, OPTIONS',
    if (requestedHeaders != null)
      'access-control-allow-headers': requestedHeaders,
    'access-control-max-age': '600',
    if (requestsPrivateNetwork) 'access-control-allow-private-network': 'true',
    'vary': 'Origin',
  });
}

shelf.Response _addVaryOrigin(shelf.Response response) {
  final vary = response.headers['vary'];
  if (vary == null) {
    return response.change(headers: {'vary': 'Origin'});
  }
  final fields = vary.split(',').map((field) => field.trim().toLowerCase());
  if (fields.contains('origin') || fields.contains('*')) {
    return response;
  }
  return response.change(headers: {'vary': '$vary, Origin'});
}
