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

/// Matches the loopback origins that [corsMiddleware] allows: `localhost`,
/// `127.0.0.1`, and `[::1]`, with `http` or `https` and any port.
final loopbackOriginPattern =
    RegExp(r'^https?://(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?$');

/// Returns middleware that lets pages on loopback origins make CORS requests
/// to the inner handler.
///
/// [loopbackOriginPattern] matches the allowed origins.
///
/// For a request from an allowed origin, every response gets
/// `Access-Control-Allow-Origin` with that origin and
/// `Access-Control-Allow-Credentials: true`. This includes error responses,
/// and the 500 response that replaces an error that the inner handler throws.
/// A preflight request gets a 204 response, and the inner handler doesn't see
/// it.
///
/// A request from another origin, or a request with no `Origin` header, goes
/// to the inner handler unchanged. This middleware adds no CORS headers to its
/// response, and an error that the inner handler throws for it goes through.
///
/// Every response that this middleware returns gets `Vary: Origin`, because
/// its CORS headers depend on the `Origin` of the request.
shelf.Middleware corsMiddleware() {
  return (innerHandler) => (request) async {
        final origin = request.headers['origin'];
        if (origin == null || !loopbackOriginPattern.hasMatch(origin)) {
          return _addVaryOrigin(await innerHandler(request));
        }

        if (request.method == 'OPTIONS' &&
            request.headers.containsKey('access-control-request-method')) {
          return _preflightResponse(request, origin);
        }

        shelf.Response response;
        try {
          response = await innerHandler(request);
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
