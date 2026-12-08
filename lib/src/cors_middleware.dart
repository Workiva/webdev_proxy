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

/// Matches the loopback origins that [corsMiddleware] always allows:
/// `localhost` and its subdomains, `127.0.0.1`, and `[::1]`, with `http` or
/// `https` and any port.
final loopbackOriginPattern = RegExp(
    r'^https?://(?:(?:[^:]+\.)?localhost|127\.0\.0\.1|\[::1\])(?::\d+)?$');

/// Returns middleware that lets pages on allowed origins make CORS requests
/// to the inner handler.
///
/// Loopback origins (see [loopbackOriginPattern]) are always allowed.
/// [allowedOrigins] adds exact origins, in the form that [parseCorsOrigin]
/// returns.
///
/// For a request from an allowed origin, every response gets
/// `Access-Control-Allow-Origin` with that origin and
/// `Access-Control-Allow-Credentials: true`. This includes error responses,
/// and the 500 response that replaces an error that the inner handler throws.
/// A preflight request gets a 204 response, and the inner handler doesn't see
/// it.
///
/// A request from another origin, or a request with no `Origin` header, goes
/// to the inner handler unchanged, and its response gets no CORS headers.
///
/// Every response gets `Vary: Origin`, because its CORS headers depend on the
/// `Origin` of the request.
shelf.Middleware corsMiddleware({Iterable<String> allowedOrigins = const []}) {
  final exactOrigins = allowedOrigins.toSet();
  bool isAllowed(String origin) =>
      loopbackOriginPattern.hasMatch(origin) || exactOrigins.contains(origin);

  return (innerHandler) => (request) async {
        final origin = request.headers['origin'];
        if (origin == null || !isAllowed(origin)) {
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

/// Returns [value] as an origin that [corsMiddleware] can match, for example
/// `https://dev.example.com:8443`.
///
/// The scheme and the host become lowercase, and a default port goes away,
/// the same as in the `Origin` header that a browser sends.
///
/// Throws a [FormatException] if [value] isn't an `http` or `https` URL with
/// a host and nothing after the port.
String parseCorsOrigin(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.path.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw FormatException(
        'Expected an http or https origin with no path, for example '
        'https://dev.example.com:8443',
        value);
  }
  return uri.origin;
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
