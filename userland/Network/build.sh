#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Network.framework: Finch's Swift API over BSD sockets and DNS-SD.
#   userland/Network/build.sh -> build/root/System/Library/Frameworks/Network.framework
set -euo pipefail
FINCH_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NGHTTP2="${FINCH_ROOT}/build/obj/nghttp2" NGHTTP3="${FINCH_ROOT}/build/obj/nghttp3"
"${FINCH_ROOT}/userland/Foundation/nghttp2.sh"
"${FINCH_ROOT}/userland/Foundation/nghttp3.sh"
export FINCH_OBJC_FLAGS="-DNGHTTP2_STATICLIB -I${NGHTTP2}/include -DNGHTTP3_STATICLIB -I${NGHTTP3}/include"
exec "${FINCH_ROOT}/tools/build-swift-framework.sh" Network 5812 \
    "${FINCH_ROOT}/userland/Network/Network.swift" \
    "${FINCH_ROOT}/userland/Network/Endpoints.swift" \
    "${FINCH_ROOT}/userland/Network/Protocols.swift" \
    "${FINCH_ROOT}/userland/Network/SocketSupport.swift" \
    "${FINCH_ROOT}/userland/Network/Engine.swift" \
    "${FINCH_ROOT}/userland/Network/Proxy.swift" \
    "${FINCH_ROOT}/userland/Network/ProxyTunnel.swift" \
    "${FINCH_ROOT}/userland/Network/Relay.swift" \
    "${FINCH_ROOT}/userland/Network/ObliviousHTTP.swift" \
    "${FINCH_ROOT}/userland/Network/WebSocket.swift" \
    "${FINCH_ROOT}/userland/Network/Framer.swift" \
    "${FINCH_ROOT}/userland/Network/QUIC.swift" \
    "${FINCH_ROOT}/userland/Network/QUICSession.swift" \
    "${FINCH_ROOT}/userland/Network/EthernetChannel.swift" \
    "${FINCH_ROOT}/userland/Network/Connection.swift" \
    "${FINCH_ROOT}/userland/Network/ProtocolStacks.swift" \
    "${FINCH_ROOT}/userland/Network/NetworkConnection.swift" \
    "${FINCH_ROOT}/userland/Network/NetworkListener.swift" \
    "${FINCH_ROOT}/userland/Network/NetworkBrowser.swift" \
    "${FINCH_ROOT}/userland/Network/Listener.swift" \
    "${FINCH_ROOT}/userland/Network/Browser.swift" \
    "${FINCH_ROOT}/userland/Network/ConnectionGroup.swift" \
    "${FINCH_ROOT}/userland/Network/CAPI.swift" \
    "${FINCH_ROOT}/userland/Network/CAPIConnection.swift" \
    "${FINCH_ROOT}/userland/Network/CAPIServices.swift" \
    "${FINCH_ROOT}/userland/Network/CAPIProtocols.swift" \
    "${FINCH_ROOT}/userland/Network/network.m" "${FINCH_ROOT}/userland/Network/NetworkGlobals.m" \
    "${FINCH_ROOT}/userland/Network/RelayHTTP.m" "${FINCH_ROOT}/userland/Network/ObliviousHTTP.m" -- -framework Foundation -framework Security -framework SystemConfiguration \
    -L"${FINCH_ROOT}/build/root/usr/lib/system" -lsystem_dnssd "${NGHTTP2}/libnghttp2.a" "${NGHTTP3}/libnghttp3.a"
