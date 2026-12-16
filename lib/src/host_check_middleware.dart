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

const _wildcardHostnames = {'any', '0.0.0.0', '::'};

/// Returns middleware that answers 403 to requests whose `Host` header names
/// a host other than `localhost`, [hostname], or an IP address.
///
/// This protects against DNS rebinding. The proxy sends its own `Host` header
/// to `webdev serve`, so webdev cannot make this check itself. A wildcard
/// [hostname] (`any`, `0.0.0.0`, or `::`) allows every host, as in webdev.
shelf.Middleware hostCheckMiddleware(String hostname) {
  final allowedHostname = hostname.toLowerCase();
  if (_wildcardHostnames.contains(allowedHostname)) {
    return (innerHandler) => innerHandler;
  }

  return (innerHandler) => (request) {
        final hostHeader = request.headers[HttpHeaders.hostHeader];
        final host = hostHeader == null
            ? null
            : Uri.tryParse('http://$hostHeader')?.host;
        if (host == null ||
            (host != 'localhost' &&
                host != allowedHostname &&
                InternetAddress.tryParse(host) == null)) {
          log.warning('Rejected request with Host "$hostHeader". '
              'Pass --hostname to allow this host.');
          return shelf.Response.forbidden('Forbidden');
        }
        return innerHandler(request);
      };
}
