#!/bin/sh
# Fails the build if the compiled app links networking frameworks or imports networking symbols.
# Usage: privacy-check.sh <path to executable>
# Also checks the Debug "*.debug.dylib" next to the executable (Xcode puts the code there in Debug builds).
#
# This is a tripwire, not a proof: APIs that are legitimate for local files (Data(contentsOf:),
# String(contentsOf:)) cannot be told apart from network use in the binary. PrivacyGuardTests checks the
# sources for those; an OS-level outbound block (docs/04) is the real enforcement.
set -eu

BIN="${1:?usage: privacy-check.sh <executable>}"
DIR="$(dirname "$BIN")"

# Undefined (imported) symbols that mean network access:
# - Foundation/CFNetwork URL loading, streams to hosts, HTTP messages, host resolution, Bonjour;
# - Network.framework (Swift symbols "$s7Network…", C functions "nw_…");
# - BSD sockets; WebKit, CloudKit, iCloud key-value store; SwiftUI's AsyncImage (loads remote URLs).
FORBIDDEN='URLSession|NSURLConnection|NSURLRequest|URLRequest|NSURLDownload|NWConnection|NWListener|NWBrowser|NWEndpoint|NWPathMonitor|\$s7Network|_nw_|CFSocket|CFStreamCreatePairWithSocket|CFReadStreamCreateForHTTPRequest|CFHTTP|CFHost|CFNetService|NSNetService|NSStream|getStreamsToHost|SCNetworkReachability|DNSService|_gethostbyname|_getaddrinfo$|_connect$|_connectx$|_sendto$|_send$|_sendmsg$|_recvfrom$|_recvmsg$|_socket$|_bind$|_listen$|_accept$|WKWebView|CKContainer|CKDatabase|NSUbiquitousKeyValueStore|AsyncImage'

# Frameworks that must not be linked at all.
FORBIDDEN_LINKS='/Network\.framework/|/WebKit\.framework/|/CFNetwork\.framework/|/CloudKit\.framework/|libswiftNetwork|libnetwork\.dylib'

status=0
for f in "$BIN" "$DIR"/*.debug.dylib; do
  [ -f "$f" ] || continue
  hits="$(xcrun nm -u -j "$f" 2>/dev/null | grep -E "$FORBIDDEN" || true)"
  if [ -n "$hits" ]; then
    echo "error: Privacy guard: networking symbols found in $(basename "$f"):"
    echo "$hits" | sed 's/^/error:   /'
    status=1
  fi
  links="$(otool -L "$f" 2>/dev/null | tail -n +2 | grep -E "$FORBIDDEN_LINKS" || true)"
  if [ -n "$links" ]; then
    echo "error: Privacy guard: networking frameworks linked by $(basename "$f"):"
    echo "$links" | sed 's/^/error:   /'
    status=1
  fi
done

if [ "$status" -eq 0 ]; then
  echo "Privacy guard: no networking symbols in $(basename "$BIN")"
fi
exit "$status"
