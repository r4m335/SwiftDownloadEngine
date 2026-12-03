import Foundation

/// Page bridge for optional MSE capture. Bytes are copied from `appendBuffer`
/// only while an explicit capture is active for that MediaSource.
public enum BrowserMSECaptureBridge {
    public static let messageName = "browserMSECapture"
    public static let maximumChunkBytes = 256 * 1024

    public static let script = #"""
    (function() {
        "use strict";
        if (window.__lidMSECapture) { return; }

        var captures = Object.create(null);
        var mediaSourceURLs = typeof WeakMap === "function" ? new WeakMap() : null;
        var sourceBufferInfo = typeof WeakMap === "function" ? new WeakMap() : null;
        var mediaSourceBufferList = typeof WeakMap === "function" ? new WeakMap() : null;
        var MAX_CHUNK_BYTES = 262144;
        var protectionObserved = false;
        var preCaptureLimits = {
            maxMediaBytesPerTrack: 10 * 1024 * 1024,
            maxTotalMediaBytes: 20 * 1024 * 1024
        };
        var globalAppendCounter = 0;

        function post(message) {
            try {
                var handler = window.webkit && window.webkit.messageHandlers &&
                    window.webkit.messageHandlers.browserMSECapture;
                if (handler) { handler.postMessage(message); }
            } catch (_) {}
        }

        function bytesToBase64(bytes) {
            var binary = "";
            for (var offset = 0; offset < bytes.length; offset += 0x8000) {
                binary += String.fromCharCode.apply(null, bytes.subarray(offset, Math.min(offset + 0x8000, bytes.length)));
            }
            return btoa(binary);
        }

        function digestHex(bytes) {
            if (!window.crypto || !window.crypto.subtle) {
                return Promise.reject(new Error("SHA-256 is unavailable"));
            }
            var exactBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
            return window.crypto.subtle.digest("SHA-256", exactBuffer).then(function(buffer) {
                return Array.prototype.map.call(new Uint8Array(buffer), function(value) {
                    return value.toString(16).padStart(2, "0");
                }).join("");
            });
        }

        function toUint8Array(data) {
            if (!data) { return new Uint8Array(0); }
            if (data instanceof ArrayBuffer) { return new Uint8Array(data); }
            if (ArrayBuffer.isView(data)) {
                return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
            }
            return new Uint8Array(0);
        }

        function getBoxTypes(bytes) {
            var types = [];
            if (!bytes || bytes.length < 8) { return types; }
            var offset = 0;
            var len = bytes.length;
            while (offset + 8 <= len) {
                var size = ((bytes[offset] << 24) | (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0;
                var type = String.fromCharCode(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7]);
                types.push(type);
                if (size === 1) {
                    if (offset + 16 > len) { break; }
                    var high = ((bytes[offset + 8] << 24) | (bytes[offset + 9] << 16) | (bytes[offset + 10] << 8) | bytes[offset + 11]) >>> 0;
                    var low = ((bytes[offset + 12] << 24) | (bytes[offset + 13] << 16) | (bytes[offset + 14] << 8) | bytes[offset + 15]) >>> 0;
                    var bigSize = high * 4294967296 + low;
                    if (bigSize <= 16) { break; }
                    offset += bigSize;
                } else if (size === 0) {
                    break;
                } else if (size < 8) {
                    break;
                } else {
                    offset += size;
                }
            }
            return types;
        }

        function isInitializationSegment(bytes) {
            var boxes = getBoxTypes(bytes);
            return boxes.indexOf("moov") !== -1 && boxes.indexOf("moof") === -1;
        }

        function areBytesEqual(a, b) {
            if (!a || !b) { return false; }
            if (a.length !== b.length) { return false; }
            for (var i = 0; i < a.length; i++) {
                if (a[i] !== b[i]) { return false; }
            }
            return true;
        }

        function evictPreCaptureMediaFragments(info) {
            while (info.totalMediaBytes > preCaptureLimits.maxMediaBytesPerTrack && info.mediaFragments.length > 0) {
                var evicted = info.mediaFragments.shift();
                info.totalMediaBytes -= evicted.byteLength;
            }
        }

        function activeCaptureForMediaSourceURL(objectURL) {
            var keys = Object.keys(captures);
            for (var i = 0; i < keys.length; i++) {
                var session = captures[keys[i]];
                if (session && session.mediaSourceURL === objectURL && !session.finishing) {
                    return session;
                }
            }
            return null;
        }

        function failCapture(session, reason) {
            if (!session || session.finishing) { return; }
            delete captures[session.captureID];
            post({
                kind: "failure",
                captureID: session.captureID,
                documentID: session.documentID,
                reason: reason
            });
        }

        function cancelAllCaptures(reason) {
            var keys = Object.keys(captures);
            for (var i = 0; i < keys.length; i++) {
                var session = captures[keys[i]];
                if (!session) { continue; }
                delete captures[keys[i]];
                post({
                    kind: "cancel",
                    captureID: session.captureID,
                    documentID: session.documentID,
                    reason: reason
                });
            }
        }

        function enqueueSegment(session, trackIndex, bytes, timestampOffset) {
            if (!bytes || bytes.length === 0) { return; }
            var segmentIndex = session.nextSegmentIndex[trackIndex] || 0;
            session.nextSegmentIndex[trackIndex] = segmentIndex + 1;
            var offset = 0;
            while (offset < bytes.length) {
                var end = Math.min(offset + session.chunkSize, bytes.length);
                session.queue.push({
                    trackIndex: trackIndex,
                    segmentIndex: segmentIndex,
                    bytes: bytes.subarray(offset, end),
                    isSegmentEnd: end >= bytes.length,
                    timestampOffset: Number(timestampOffset) || 0,
                    appendTimestamp: Date.now()
                });
                offset = end;
            }
            if (session.metadataAcked) {
                pump(session);
            }
        }

        function pump(session) {
            if (session.awaitingAck || session.sending) { return; }
            if (session.queue.length === 0) {
                if (session.finishing && !session.completedPosted) {
                    session.completedPosted = true;
                    post({
                        kind: "complete",
                        captureID: session.captureID,
                        documentID: session.documentID
                    });
                    session.awaitingAck = true;
                }
                return;
            }
            session.sending = true;
            var item = session.queue.shift();
            digestHex(item.bytes).then(function(checksum) {
                post({
                    kind: "chunk",
                    captureID: session.captureID,
                    documentID: session.documentID,
                    chunkIndex: session.chunkIndex,
                    offset: session.offset,
                    trackIndex: item.trackIndex,
                    segmentIndex: item.segmentIndex,
                    base64: bytesToBase64(item.bytes),
                    sha256: checksum,
                    isSegmentEnd: item.isSegmentEnd === true,
                    timestampOffset: item.timestampOffset,
                    appendTimestamp: item.appendTimestamp
                });
                session.awaitingAck = true;
                session.chunkIndex += 1;
                session.offset += item.bytes.length;
                session.sending = false;
            }).catch(function(error) {
                session.sending = false;
                post({
                    kind: "failure",
                    captureID: session.captureID,
                    documentID: session.documentID,
                    reason: String(error && error.message || error)
                });
                delete captures[session.captureID];
            });
        }

        function collectMimeTypes(mediaSource) {
            var mimeTypes = [];
            try {
                var buffers = (mediaSourceBufferList && mediaSourceBufferList.get(mediaSource)) ||
                              (mediaSource && mediaSource.sourceBuffers);
                if (!buffers) { return mimeTypes; }
                for (var i = 0; i < buffers.length; i++) {
                    var buffer = buffers[i];
                    var info = sourceBufferInfo && sourceBufferInfo.get(buffer);
                    var mime = (info && info.mimeType) || buffer.type || null;
                    if (mime && mimeTypes.indexOf(String(mime)) === -1) {
                        mimeTypes.push(String(mime));
                    }
                }
            } catch (_) {}
            return mimeTypes;
        }

        function start(mediaSourceURL, captureID, requestedChunkSize, requestedDocumentID) {
            if (protectionObserved) {
                post({
                    kind: "failure",
                    captureID: captureID,
                    reason: "protected media detected"
                });
                return;
            }
            var registry = window.__lidBlobRegistry || null;
            var registered = null;
            try { registered = registry && registry[String(mediaSourceURL)]; } catch (_) {}
            if (!registered || registered.kind !== "mediaSource" || !registered.mediaSource) {
                post({
                    kind: "failure",
                    captureID: captureID,
                    reason: "MediaSource session is unavailable"
                });
                return;
            }
            var mediaSource = registered.mediaSource;
            var mimeTypes = collectMimeTypes(mediaSource);
            if (!mimeTypes.length) {
                post({
                    kind: "failure",
                    captureID: captureID,
                    reason: "No SourceBuffer MIME types are available yet"
                });
                return;
            }

            for (var m = 0; m < mimeTypes.length; m++) {
                if (mimeTypes[m].indexOf("webm") !== -1) {
                    post({
                        kind: "failure",
                        captureID: captureID,
                        reason: "WebM MSE sessions are not reconstructed by this prototype."
                    });
                    return;
                }
            }

            var buffers = (mediaSourceBufferList && mediaSourceBufferList.get(mediaSource)) ||
                          (mediaSource && mediaSource.sourceBuffers) || [];
            for (var b = 0; b < buffers.length; b++) {
                var sb = buffers[b];
                var sInfo = sourceBufferInfo && sourceBufferInfo.get(sb);
                if (sInfo) {
                    if (sInfo.initChanged) {
                        post({
                            kind: "failure",
                            captureID: captureID,
                            reason: "Multiple distinct initialization segments detected (codec or representation switch not supported by prototype reconstruction)."
                        });
                        return;
                    }
                    if (sInfo.appendsCount > 0 && !sInfo.initSegment) {
                        post({
                            kind: "failure",
                            captureID: captureID,
                            reason: "Missing initialization segment for MediaSource buffer. Playback started before capture without retained initialization data."
                        });
                        return;
                    }
                }
            }

            var chunkSize = Math.max(1, Math.min(MAX_CHUNK_BYTES, Number(requestedChunkSize) || MAX_CHUNK_BYTES));
            captures[captureID] = {
                captureID: captureID,
                documentID: requestedDocumentID || registered.documentID || null,
                mediaSourceURL: String(mediaSourceURL),
                mediaSource: mediaSource,
                mimeTypes: mimeTypes,
                chunkSize: chunkSize,
                chunkIndex: 0,
                offset: 0,
                queue: [],
                nextSegmentIndex: {},
                awaitingAck: true,
                sending: false,
                finishing: false,
                completedPosted: false,
                metadataAcked: false
            };
            var session = captures[captureID];

            try {
                mediaSource.addEventListener("sourceended", function() {
                    if (session && !session.completedPosted) {
                        session.finishing = true;
                        pump(session);
                    }
                });
                mediaSource.addEventListener("sourceclose", function() {
                    failCapture(session, "MediaSource was detached from the document");
                });
                mediaSource.addEventListener("error", function() {
                    failCapture(session, "MediaSource error");
                });
            } catch (_) {}

            // Late-start handoff: retrieve retained initialization segments & media fragments
            // 1. Enqueue each track's retained init segment as segment 0
            for (var t = 0; t < mimeTypes.length; t++) {
                var targetMime = mimeTypes[t];
                for (var sbIdx = 0; sbIdx < buffers.length; sbIdx++) {
                    var buf = buffers[sbIdx];
                    var bInfo = sourceBufferInfo && sourceBufferInfo.get(buf);
                    if (bInfo && String(bInfo.mimeType) === String(targetMime)) {
                        if (bInfo.initSegment) {
                            enqueueSegment(session, t, bInfo.initSegment, 0);
                        }
                        break;
                    }
                }
            }

            // 2. Collect all retained media fragments from all buffers, sort by appendOrder
            var allFragments = [];
            for (var sbIdx = 0; sbIdx < buffers.length; sbIdx++) {
                var buf = buffers[sbIdx];
                var bInfo = sourceBufferInfo && sourceBufferInfo.get(buf);
                if (bInfo && bInfo.mediaFragments.length > 0) {
                    var tIdx = 0;
                    for (var t = 0; t < mimeTypes.length; t++) {
                        if (String(mimeTypes[t]) === String(bInfo.mimeType)) {
                            tIdx = t;
                            break;
                        }
                    }
                    for (var f = 0; f < bInfo.mediaFragments.length; f++) {
                        var frag = bInfo.mediaFragments[f];
                        allFragments.push({
                            trackIndex: tIdx,
                            bytes: frag.bytes,
                            appendOrder: frag.appendOrder,
                            timestampOffset: frag.timestampOffset
                        });
                    }
                }
            }
            allFragments.sort(function(a, b) { return a.appendOrder - b.appendOrder; });
            for (var fIdx = 0; fIdx < allFragments.length; fIdx++) {
                var item = allFragments[fIdx];
                enqueueSegment(session, item.trackIndex, item.bytes, item.timestampOffset);
            }

            post({
                kind: "metadata",
                captureID: captureID,
                documentID: requestedDocumentID || registered.documentID || null,
                mediaSourceURL: String(mediaSourceURL),
                mimeTypes: mimeTypes,
                isPotentiallyProtected: protectionObserved
            });
        }

        function acknowledge(captureID, accepted) {
            var session = captures[captureID];
            if (!session) { return; }
            if (!accepted) {
                delete captures[captureID];
                return;
            }
            session.awaitingAck = false;
            session.metadataAcked = true;
            if (session.completedPosted && session.queue.length === 0) {
                delete captures[captureID];
                return;
            }
            pump(session);
        }

        function stop(captureID) {
            var session = captures[captureID];
            if (!session) { return; }
            session.finishing = true;
            pump(session);
        }

        function cancel(captureID) {
            var session = captures[captureID];
            if (!session) { return; }
            delete captures[captureID];
            post({ kind: "cancel", captureID: captureID, documentID: session.documentID });
        }

        try {
            if (window.URL && typeof window.URL.createObjectURL === "function") {
                var originalCreateObjectURL = window.URL.createObjectURL;
                window.URL.createObjectURL = function(object) {
                    var objectURL = originalCreateObjectURL.apply(this, arguments);
                    try {
                        if (window.MediaSource && object instanceof window.MediaSource) {
                            if (mediaSourceURLs) { mediaSourceURLs.set(object, objectURL); }
                            window.__lidBlobRegistry = window.__lidBlobRegistry || Object.create(null);
                            window.__lidBlobRegistry[objectURL] = {
                                kind: "mediaSource",
                                mediaSource: object,
                                documentID: (window.__lidMediaDocumentID || null)
                            };
                        }
                    } catch (_) {}
                    return objectURL;
                };
            }
            if (window.URL && typeof window.URL.revokeObjectURL === "function") {
                var originalRevokeObjectURL = window.URL.revokeObjectURL;
                window.URL.revokeObjectURL = function(url) {
                    try {
                        var active = activeCaptureForMediaSourceURL(String(url));
                        if (active) {
                            failCapture(active, "MediaSource URL was revoked");
                        }
                    } catch (_) {}
                    return originalRevokeObjectURL.apply(this, arguments);
                };
            }
        } catch (_) {}

        try {
            if (navigator && typeof navigator.requestMediaKeySystemAccess === "function") {
                var originalRequest = navigator.requestMediaKeySystemAccess;
                navigator.requestMediaKeySystemAccess = function() {
                    protectionObserved = true;
                    return originalRequest.apply(this, arguments);
                };
            }
        } catch (_) {}

        try {
            if (window.MediaSource && window.MediaSource.prototype) {
                var originalAddSourceBuffer = window.MediaSource.prototype.addSourceBuffer;
                if (typeof originalAddSourceBuffer === "function") {
                    window.MediaSource.prototype.addSourceBuffer = function(mimeType) {
                        var buffer = originalAddSourceBuffer.apply(this, arguments);
                        try {
                            var objectURL = mediaSourceURLs ? mediaSourceURLs.get(this) : null;
                            var sbState = {
                                mimeType: String(mimeType || ""),
                                mediaSourceURL: objectURL || null,
                                mediaSource: this,
                                initSegment: null,
                                initBoxTypes: [],
                                mediaFragments: [],
                                totalMediaBytes: 0,
                                hasMultipleInitSegments: false,
                                initChanged: false,
                                appendsCount: 0
                            };
                            if (sourceBufferInfo) {
                                sourceBufferInfo.set(buffer, sbState);
                            }
                            if (mediaSourceBufferList) {
                                var list = mediaSourceBufferList.get(this) || [];
                                list.push(buffer);
                                mediaSourceBufferList.set(this, list);
                            }
                            buffer.addEventListener("error", function() {
                                var info = sourceBufferInfo && sourceBufferInfo.get(buffer);
                                var objectURL = info && info.mediaSourceURL;
                                failCapture(
                                    objectURL ? activeCaptureForMediaSourceURL(objectURL) : null,
                                    "SourceBuffer error"
                                );
                            });
                            buffer.addEventListener("abort", function() {
                                // Handled if needed
                            });
                            buffer.addEventListener("updateend", function() {
                                var info = sourceBufferInfo && sourceBufferInfo.get(buffer);
                                var objectURL = info && info.mediaSourceURL;
                                var session = objectURL ? activeCaptureForMediaSourceURL(objectURL) : null;
                                if (session && session.finishing) { pump(session); }
                            });
                        } catch (_) {}
                        return buffer;
                    };
                }

                var originalEndOfStream = window.MediaSource.prototype.endOfStream;
                if (typeof originalEndOfStream === "function") {
                    window.MediaSource.prototype.endOfStream = function() {
                        try {
                            var objectURL = mediaSourceURLs ? mediaSourceURLs.get(this) : null;
                            var session = objectURL ? activeCaptureForMediaSourceURL(objectURL) : null;
                            if (session) { session.finishing = true; pump(session); }
                        } catch (_) {}
                        return originalEndOfStream.apply(this, arguments);
                    };
                }
                var originalRemoveSourceBuffer = window.MediaSource.prototype.removeSourceBuffer;
                if (typeof originalRemoveSourceBuffer === "function") {
                    window.MediaSource.prototype.removeSourceBuffer = function(buffer) {
                        try {
                            var objectURL = mediaSourceURLs ? mediaSourceURLs.get(this) : null;
                            var session = objectURL ? activeCaptureForMediaSourceURL(objectURL) : null;
                            if (session) { failCapture(session, "SourceBuffer was detached"); }
                            if (mediaSourceBufferList) {
                                var list = mediaSourceBufferList.get(this) || [];
                                var idx = list.indexOf(buffer);
                                if (idx !== -1) { list.splice(idx, 1); }
                            }
                        } catch (_) {}
                        return originalRemoveSourceBuffer.apply(this, arguments);
                    };
                }
            }
        } catch (_) {}

        try {
            if (window.SourceBuffer && window.SourceBuffer.prototype) {
                var originalAppendBuffer = window.SourceBuffer.prototype.appendBuffer;
                if (typeof originalAppendBuffer === "function") {
                    window.SourceBuffer.prototype.appendBuffer = function(data) {
                        try {
                            var info = sourceBufferInfo && sourceBufferInfo.get(this);
                            if (info) {
                                var bytes = toUint8Array(data);
                                var copy = new Uint8Array(bytes.length);
                                copy.set(bytes);
                                info.appendsCount += 1;

                                var isInit = isInitializationSegment(copy);
                                if (isInit) {
                                    if (info.initSegment) {
                                        if (!areBytesEqual(info.initSegment, copy)) {
                                            info.hasMultipleInitSegments = true;
                                            info.initChanged = true;
                                            var objectURL = info.mediaSourceURL;
                                            var session = objectURL ? activeCaptureForMediaSourceURL(objectURL) : null;
                                            if (session) {
                                                failCapture(session, "Multiple distinct initialization segments detected (codec or representation switch not supported by prototype reconstruction).");
                                                return originalAppendBuffer.apply(this, arguments);
                                            }
                                        }
                                    } else {
                                        info.initSegment = copy;
                                        info.initBoxTypes = getBoxTypes(copy);
                                    }
                                } else {
                                    var objectURL = info.mediaSourceURL;
                                    var session = objectURL ? activeCaptureForMediaSourceURL(objectURL) : null;
                                    // Only buffer media fragments when an explicit capture session is active
                                    // to eliminate unbounded WebKit JavaScript heap memory accumulation.
                                    if (session) {
                                        info.mediaFragments.push({
                                            bytes: copy,
                                            byteLength: copy.length,
                                            timestamp: Date.now(),
                                            appendOrder: ++globalAppendCounter,
                                            timestampOffset: Number(this.timestampOffset) || 0
                                        });
                                        info.totalMediaBytes += copy.length;
                                        evictPreCaptureMediaFragments(info);
                                    }
                                }

                                var objectURL = info.mediaSourceURL;
                                var session = objectURL ? activeCaptureForMediaSourceURL(objectURL) : null;
                                if (session && !protectionObserved) {
                                    if (info.initChanged) {
                                        failCapture(session, "Multiple distinct initialization segments detected (codec or representation switch not supported by prototype reconstruction).");
                                        return originalAppendBuffer.apply(this, arguments);
                                    }
                                    var mimeTypes = session.mimeTypes || [];
                                    var trackIndex = 0;
                                    var mime = info.mimeType || this.type || "";
                                    for (var i = 0; i < mimeTypes.length; i++) {
                                        if (String(mimeTypes[i]) === String(mime)) {
                                            trackIndex = i;
                                            break;
                                        }
                                    }
                                    enqueueSegment(session, trackIndex, copy, this.timestampOffset || 0);
                                }
                            }
                        } catch (_) {}
                        return originalAppendBuffer.apply(this, arguments);
                    };
                }
            }
        } catch (_) {}

        window.__lidMSECapture = {
            start: start,
            acknowledge: acknowledge,
            stop: stop,
            cancel: cancel,
            getPreCaptureState: function(sourceBuffer) {
                return sourceBufferInfo && sourceBufferInfo.get(sourceBuffer);
            },
            setPreCaptureLimits: function(trackLimit, totalLimit) {
                if (typeof trackLimit === "number") { preCaptureLimits.maxMediaBytesPerTrack = trackLimit; }
                if (typeof totalLimit === "number") { preCaptureLimits.maxTotalMediaBytes = totalLimit; }
            }
        };

        try {
            window.addEventListener("pagehide", function() {
                cancelAllCaptures("Document navigation interrupted MSE capture");
            });
            window.addEventListener("beforeunload", function() {
                cancelAllCaptures("Document navigation interrupted MSE capture");
            });
        } catch (_) {}
    })();
    """#

    public static func startCommand(
        mediaSourceURL: String,
        captureID: String,
        documentID: String? = nil,
        chunkSize: Int = maximumChunkBytes
    ) -> String {
        let escapedURL = jsString(mediaSourceURL)
        let escapedID = jsString(captureID)
        let escapedDocumentID = documentID.map(jsString) ?? "null"
        return "window.__lidMSECapture.start(\(escapedURL), \(escapedID), \(min(maximumChunkBytes, max(1, chunkSize))), \(escapedDocumentID));"
    }

    public static func acknowledgeCommand(captureID: String, accepted: Bool) -> String {
        "window.__lidMSECapture.acknowledge(\(jsString(captureID)), \(accepted ? "true" : "false"));"
    }

    public static func stopCommand(captureID: String) -> String {
        "window.__lidMSECapture.stop(\(jsString(captureID)));"
    }

    public static func cancelCommand(captureID: String) -> String {
        "window.__lidMSECapture.cancel(\(jsString(captureID)));"
    }

    private static func jsString(_ value: String) -> String {
        let data = tryLogged({ try JSONSerialization.data(
            withJSONObject: [value],
            options: [.withoutEscapingSlashes]
        ) })
        let encoded = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(encoded.dropFirst().dropLast())
    }
}

