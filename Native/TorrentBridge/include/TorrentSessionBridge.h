//
//  TorrentSessionBridge.h
//  SwiftDownloadEngine - Torrent Subsystem (Milestones 1-3)
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Lifecycle state reported by libtorrent for an individual torrent.
typedef NS_ENUM(NSInteger, TorrentBridgeState) {
    TorrentBridgeStateQueued = 0,
    TorrentBridgeStateChecking = 1,
    TorrentBridgeStateDownloading = 2,
    TorrentBridgeStateFinished = 3,
    TorrentBridgeStateSeeding = 4,
    TorrentBridgeStatePaused = 5,
    TorrentBridgeStateError = 6,
    TorrentBridgeStateRemoved = 7
};

/// Point-in-time status snapshot for a torrent managed by libtorrent.
NS_SWIFT_NAME(TorrentBridgeStatus)
@interface TorrentBridgeStatus : NSObject

@property (nonatomic, readonly, copy) NSString *infoHash;
@property (nonatomic, readonly, nullable, copy) NSString *infoHashV1;
@property (nonatomic, readonly, nullable, copy) NSString *infoHashV2;
@property (nonatomic, readonly) BOOL isHybrid;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy) NSString *savePath;
@property (nonatomic, readonly) TorrentBridgeState state;
@property (nonatomic, readonly) int64_t totalDone;
@property (nonatomic, readonly) int64_t totalWanted;
@property (nonatomic, readonly) int64_t allTimeUpload;
@property (nonatomic, readonly) int64_t allTimeDownload;
@property (nonatomic, readonly) double downloadPayloadRate;
@property (nonatomic, readonly) double uploadPayloadRate;
@property (nonatomic, readonly) NSInteger numPeers;
@property (nonatomic, readonly) NSInteger numSeeds;
@property (nonatomic, readonly) float progress;
@property (nonatomic, readonly, nullable, copy) NSString *errorMessage;

- (instancetype)initWithInfoHash:(NSString *)infoHash
                      infoHashV1:(nullable NSString *)infoHashV1
                      infoHashV2:(nullable NSString *)infoHashV2
                            name:(NSString *)name
                        savePath:(NSString *)savePath
                           state:(TorrentBridgeState)state
                       totalDone:(int64_t)totalDone
                     totalWanted:(int64_t)totalWanted
                   allTimeUpload:(int64_t)allTimeUpload
                 allTimeDownload:(int64_t)allTimeDownload
             downloadPayloadRate:(double)downloadPayloadRate
               uploadPayloadRate:(double)uploadPayloadRate
                        numPeers:(NSInteger)numPeers
                        numSeeds:(NSInteger)numSeeds
                        progress:(float)progress
                    errorMessage:(nullable NSString *)errorMessage NS_DESIGNATED_INITIALIZER;

- (instancetype)initWithInfoHash:(NSString *)infoHash
                      infoHashV1:(nullable NSString *)infoHashV1
                      infoHashV2:(nullable NSString *)infoHashV2
                            name:(NSString *)name
                        savePath:(NSString *)savePath
                           state:(TorrentBridgeState)state
                       totalDone:(int64_t)totalDone
                     totalWanted:(int64_t)totalWanted
             downloadPayloadRate:(double)downloadPayloadRate
               uploadPayloadRate:(double)uploadPayloadRate
                        numPeers:(NSInteger)numPeers
                        numSeeds:(NSInteger)numSeeds
                        progress:(float)progress
                    errorMessage:(nullable NSString *)errorMessage;

- (instancetype)initWithInfoHash:(NSString *)infoHash
                            name:(NSString *)name
                        savePath:(NSString *)savePath
                           state:(TorrentBridgeState)state
                       totalDone:(int64_t)totalDone
                     totalWanted:(int64_t)totalWanted
             downloadPayloadRate:(double)downloadPayloadRate
               uploadPayloadRate:(double)uploadPayloadRate
                        numPeers:(NSInteger)numPeers
                        numSeeds:(NSInteger)numSeeds
                        progress:(float)progress
                    errorMessage:(nullable NSString *)errorMessage;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// Information regarding an individual file within a torrent.
NS_SWIFT_NAME(TorrentBridgeFileInfo)
@interface TorrentBridgeFileInfo : NSObject

@property (nonatomic, readonly) NSInteger index;
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, readonly) int64_t size;
@property (nonatomic, readonly) uint8_t priority;
@property (nonatomic, readonly) float progress;

- (instancetype)initWithIndex:(NSInteger)index
                         path:(NSString *)path
                         size:(int64_t)size
                     priority:(uint8_t)priority
                     progress:(float)progress NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// Status of an individual BitTorrent tracker endpoint.
typedef NS_ENUM(NSInteger, TorrentBridgeTrackerState) {
    TorrentBridgeTrackerStateNotWorking = 0,
    TorrentBridgeTrackerStateUpdating = 1,
    TorrentBridgeTrackerStateWorking = 2,
    TorrentBridgeTrackerStateNotContacted = 3
};

/// Information regarding an individual tracker registered on a torrent.
NS_SWIFT_NAME(TorrentBridgeTrackerInfo)
@interface TorrentBridgeTrackerInfo : NSObject

@property (nonatomic, readonly) NSInteger tier;
@property (nonatomic, readonly, copy) NSString *url;
@property (nonatomic, readonly) TorrentBridgeTrackerState state;
@property (nonatomic, readonly) NSInteger numPeers;
@property (nonatomic, readonly) NSInteger numSeeds;
@property (nonatomic, readonly) NSInteger numDownloaded;
@property (nonatomic, readonly, nullable, copy) NSString *message;

- (instancetype)initWithTier:(NSInteger)tier
                         url:(NSString *)url
                       state:(TorrentBridgeTrackerState)state
                    numPeers:(NSInteger)numPeers
                    numSeeds:(NSInteger)numSeeds
               numDownloaded:(NSInteger)numDownloaded
                     message:(nullable NSString *)message NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// Objective-C bridge wrapping libtorrent 2.0.x session lifecycle and transfer operations.
/// Exposes clean, pure Objective-C types to Swift without leaking C++ symbols into Swift layers.
NS_SWIFT_NAME(TorrentSessionBridge)
@interface TorrentSessionBridge : NSObject

/// Returns the libtorrent version string (e.g. "2.0.10.0").
+ (NSString *)libtorrentVersion;

/// Initializes a new torrent session bridge instance.
/// @param storagePath Root filesystem path where session data and downloaded payload files reside.
/// @param portStart Lower bound of the TCP/UDP listen port range.
/// @param portEnd Upper bound of the TCP/UDP listen port range.
- (instancetype)initWithStoragePath:(NSString *)storagePath
                          portStart:(NSUInteger)portStart
                            portEnd:(NSUInteger)portEnd NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Starts the libtorrent session and binds to the specified port range.
/// @param error Populated if session creation or socket binding fails.
/// @return YES if session initialized successfully, NO otherwise.
- (BOOL)startSession:(NSError * _Nullable * _Nullable)error;

/// Cleanly terminates the libtorrent session, releasing all listening sockets and threads.
- (void)stopSession;

/// Whether the underlying libtorrent session is running and listening.
@property (nonatomic, readonly) BOOL isListening;

/// The active port number that libtorrent is currently listening on, or 0 if inactive.
@property (nonatomic, readonly) NSUInteger listenPort;

/// The root storage path configured for this session.
@property (nonatomic, readonly, copy) NSString *storagePath;

/// The lower bound of the configured port range.
@property (nonatomic, readonly) NSUInteger portStart;

/// The upper bound of the configured port range.
@property (nonatomic, readonly) NSUInteger portEnd;

// MARK: - Milestone 3: Core Torrent Transfer Operations

/// Adds a torrent from a Magnet URI.
/// @param magnetURI RFC-compliant magnet link (e.g. magnet:?xt=urn:btih:...).
/// @param savePath Destination directory where the payload files will be stored (or nil for default storage path).
/// @param error Populated if the magnet URI is invalid or addition fails.
/// @return Lowercase hexadecimal info-hash of the added torrent, or nil on failure.
- (nullable NSString *)addTorrentWithMagnetURI:(NSString *)magnetURI
                                     savePath:(nullable NSString *)savePath
                                        error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(addTorrent(withMagnetURI:savePath:));

/// Adds a torrent from a local .torrent file path.
/// @param filePath Path to the .torrent file on disk.
/// @param savePath Destination directory where the payload files will be stored (or nil for default storage path).
/// @param error Populated if the file cannot be read or parsed.
/// @return Lowercase hexadecimal info-hash of the added torrent, or nil on failure.
- (nullable NSString *)addTorrentWithFilePath:(NSString *)filePath
                                    savePath:(nullable NSString *)savePath
                                       error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(addTorrent(withFilePath:savePath:));

/// Adds a torrent from raw .torrent file bytes.
/// @param data NSData containing bencoded torrent file.
/// @param savePath Destination directory where the payload files will be stored (or nil for default storage path).
/// @param error Populated if the data cannot be parsed.
/// @return Lowercase hexadecimal info-hash of the added torrent, or nil on failure.
- (nullable NSString *)addTorrentWithData:(NSData *)data
                                 savePath:(nullable NSString *)savePath
                                    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(addTorrent(with:savePath:));

/// Pauses an active torrent transfer.
- (BOOL)pauseTorrentWithHash:(NSString *)infoHash
                       error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(pauseTorrent(withHash:));

/// Resumes a paused torrent transfer.
- (BOOL)resumeTorrentWithHash:(NSString *)infoHash
                        error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(resumeTorrent(withHash:));

/// Queries whether a torrent has been explicitly paused by the user.
- (BOOL)isTorrentExplicitlyPausedWithHash:(NSString *)infoHash NS_SWIFT_NAME(isExplicitlyPaused(forTorrentWithHash:));

/// Explicitly sets or clears the pause invariant on a torrent handle.
- (void)setExplicitlyPaused:(BOOL)paused forTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(setExplicitlyPaused(_:forTorrentWithHash:));

/// Removes a torrent from the session, optionally deleting downloaded payload files.
- (BOOL)removeTorrentWithHash:(NSString *)infoHash
                  deleteFiles:(BOOL)deleteFiles
                        error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(removeTorrent(withHash:deleteFiles:));

/// Returns the current transfer status for a specific torrent.
- (nullable TorrentBridgeStatus *)statusForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(status(forTorrentWithHash:));

/// Returns the statuses of all active torrents currently tracked by this session.
- (NSArray<TorrentBridgeStatus *> *)allTorrentStatuses NS_SWIFT_NAME(allTorrentStatuses());

/// Drains session alerts and updates internal status caches.
- (void)pollAlerts NS_SWIFT_NAME(pollAlerts());

// MARK: - Milestone 6: Per-File Priority & Management

/// Returns the list of individual files for a torrent, or nil if metadata is not yet resolved.
/// @param infoHash Lowercase hexadecimal info-hash of the target torrent.
- (nullable NSArray<TorrentBridgeFileInfo *> *)filesForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(files(forTorrentWithHash:));

/// Sets the download priority for a specific file index (0 = do not download, 1-6 = normal, 7 = high).
/// @param priority Numerical priority value.
/// @param fileIndex 0-based index of the target file.
/// @param infoHash Lowercase hexadecimal info-hash of the target torrent.
/// @param error Populated if setting the priority fails.
/// @return YES if the priority was applied, NO otherwise.
- (BOOL)setPriority:(uint8_t)priority
      forFileAtIndex:(NSInteger)fileIndex
   inTorrentWithHash:(NSString *)infoHash
               error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setPriority(_:forFileAtIndex:inTorrentWithHash:));

/// Sets download priorities for all files within a torrent simultaneously.
/// @param priorities Array of NSNumber priorities matching file indices.
/// @param infoHash Lowercase hexadecimal info-hash of the target torrent.
/// @param error Populated if setting priorities fails.
/// @return YES if all priorities were applied, NO otherwise.
- (BOOL)setFilePriorities:(NSArray<NSNumber *> *)priorities
        inTorrentWithHash:(NSString *)infoHash
                    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setFilePriorities(_:inTorrentWithHash:));

// MARK: - Milestone 4: Fast-Resume & State Persistence

/// Requests libtorrent to generate fast-resume data for a specific torrent.
/// Note: Generation is asynchronous in libtorrent. Once ready, the resulting data
/// can be queried via -resumeDataForTorrentWithHash:
/// @param infoHash Lowercase hexadecimal info-hash of the target torrent.
/// @param error Populated if the torrent is not found or request fails.
/// @return YES if the resume data request was successfully dispatched.
- (BOOL)requestResumeDataForTorrentWithHash:(NSString *)infoHash
                                      error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(requestResumeData(forTorrentWithHash:));

/// Checks whether fast-resume data has been generated and is ready for retrieval.
- (BOOL)isResumeDataReadyForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(isResumeDataReady(forTorrentWithHash:));

/// Returns the generated fast-resume binary bytes for a torrent if available.
/// @param infoHash Lowercase hexadecimal info-hash of the target torrent.
/// @return Fast-resume NSData or nil if not yet ready or failed.
- (nullable NSData *)resumeDataForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(resumeData(forTorrentWithHash:));

/// Returns any error string associated with the last resume-data generation attempt.
- (nullable NSString *)resumeDataErrorForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(resumeDataError(forTorrentWithHash:));

/// Adds a torrent to the session from persisted fast-resume data.
/// @param resumeData Raw bencoded fast-resume bytes previously exported by libtorrent.
/// @param savePath Destination directory (or nil to use path stored inside resume data).
/// @param error Populated if resume data is corrupt, invalid, or addition fails.
/// @return Lowercase hexadecimal info-hash of the restored torrent, or nil on failure.
- (nullable NSString *)addTorrentWithResumeData:(NSData *)resumeData
                                      savePath:(nullable NSString *)savePath
                                         error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(addTorrent(withResumeData:savePath:));

// MARK: - Milestone 6.1: Direct Peer Connection & Local Swarm

/// Manually initiates a peer connection to a specific IP address and port for the given torrent.
/// Useful for deterministic local-swarm integration tests, private swarms, or known peer endpoints.
/// @param address IP address string (e.g. "127.0.0.1" or IPv6 address).
/// @param port Listening TCP port of the peer.
/// @param infoHash Lowercase hexadecimal info-hash of the target torrent.
/// @param error Populated if the torrent is invalid, not found, or address resolution fails.
/// @return YES if the connection request was dispatched to libtorrent, NO otherwise.
- (BOOL)connectPeerWithAddress:(NSString *)address
                          port:(NSUInteger)port
             toTorrentWithHash:(NSString *)infoHash
                         error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(connectPeer(address:port:toTorrentWithHash:));

// MARK: - Milestone 4.2: Sequential Download Mode & Swarm Tracker Management

/// Sets or unsets sequential piece download mode on the target torrent.
- (BOOL)setSequentialDownload:(BOOL)sequential
            inTorrentWithHash:(NSString *)infoHash
                        error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setSequentialDownload(_:inTorrentWithHash:));

/// Queries whether sequential piece download mode is active for the target torrent.
- (BOOL)isSequentialDownloadForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(isSequentialDownload(forTorrentWithHash:));

// MARK: - Milestone A.5: Piece Level Inspection & Prioritization for Sequential Swarm Streaming

/// Queries whether a specific piece index has been downloaded and verified by libtorrent.
- (BOOL)havePieceAtIndex:(NSInteger)pieceIndex
       inTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(havePiece(atIndex:inTorrentWithHash:));

/// Sets the download priority for an individual piece within a torrent (0 = do not download, 1-6 = normal, 7 = high).
- (BOOL)setPiecePriority:(uint8_t)priority
                 atIndex:(NSInteger)pieceIndex
       inTorrentWithHash:(NSString *)infoHash
                   error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setPiecePriority(_:atIndex:inTorrentWithHash:));

/// Returns the piece length in bytes for a torrent, or 0 if metadata is not yet resolved.
- (NSInteger)pieceLengthForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(pieceLength(forTorrentWithHash:));

/// Returns the total piece count for a torrent, or 0 if metadata is not yet resolved.
- (NSInteger)pieceCountForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(pieceCount(forTorrentWithHash:));

/// Retrieves all trackers currently registered for the target torrent.
- (nullable NSArray<TorrentBridgeTrackerInfo *> *)trackersForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(trackers(forTorrentWithHash:));

/// Adds a new tracker to the target torrent.
- (BOOL)addTrackerWithURL:(NSString *)trackerURL
                     tier:(NSInteger)tier
        toTorrentWithHash:(NSString *)infoHash
                    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(addTracker(url:tier:toTorrentWithHash:));

/// Removes a tracker by URL from the target torrent.
- (BOOL)removeTrackerWithURL:(NSString *)trackerURL
         fromTorrentWithHash:(NSString *)infoHash
                       error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(removeTracker(url:fromTorrentWithHash:));

/// Replaces all trackers for the target torrent with the given URL list.
- (BOOL)replaceTrackers:(NSArray<NSString *> *)trackerURLs
      inTorrentWithHash:(NSString *)infoHash
                  error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(replaceTrackers(_:inTorrentWithHash:));

/// Forces an immediate re-announce to all trackers for the target torrent.
- (BOOL)forceReannounceForTorrentWithHash:(NSString *)infoHash
                                    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(forceReannounce(forTorrentWithHash:));

// MARK: - Bandwidth & Rate Limits

/// Sets the global session download rate limit in bytes per second (0 = unlimited).
- (BOOL)setSessionDownloadLimit:(NSInteger)bytesPerSecond
                          error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setDownloadLimit(_:));

/// Sets the global session upload rate limit in bytes per second (0 = unlimited).
- (BOOL)setSessionUploadLimit:(NSInteger)bytesPerSecond
                        error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setUploadLimit(_:));

/// Sets the BitTorrent protocol encryption policy (0 = disabled, 1 = enabled, 2 = forced).
- (BOOL)setEncryptionPolicy:(NSInteger)policy
                      error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setEncryptionPolicy(_:));

/// Applies an IPv4 peer blocklist from packed little-endian (uint32_t start, uint32_t end) pairs.
/// Passing empty data clears the active IP filter.
- (BOOL)applyIPFilterPackedRanges:(NSData *)packedRanges
                            error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(applyIPFilter(packedRanges:));

/// Returns the current global session download rate limit in bytes per second (0 = unlimited).
- (NSInteger)sessionDownloadLimit NS_SWIFT_NAME(sessionDownloadLimit());

/// Returns the current global session upload rate limit in bytes per second (0 = unlimited).
- (NSInteger)sessionUploadLimit NS_SWIFT_NAME(sessionUploadLimit());

/// Sets the download rate limit for an individual torrent in bytes per second (0 = unlimited).
- (BOOL)setDownloadLimit:(NSInteger)bytesPerSecond
      forTorrentWithHash:(NSString *)infoHash
                   error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setDownloadLimit(_:forTorrentWithHash:));

/// Sets the upload rate limit for an individual torrent in bytes per second (0 = unlimited).
- (BOOL)setUploadLimit:(NSInteger)bytesPerSecond
    forTorrentWithHash:(NSString *)infoHash
                 error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(setUploadLimit(_:forTorrentWithHash:));

/// Returns the download rate limit for an individual torrent in bytes per second (0 = unlimited).
- (NSInteger)downloadLimitForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(downloadLimit(forTorrentWithHash:));

/// Returns the upload rate limit for an individual torrent in bytes per second (0 = unlimited).
- (NSInteger)uploadLimitForTorrentWithHash:(NSString *)infoHash NS_SWIFT_NAME(uploadLimit(forTorrentWithHash:));

// MARK: - Error Recovery & Piece Hash Integrity

/// Clears sticky errors and triggers a full piece hash recheck for the target torrent.
- (BOOL)recheckTorrentWithHash:(NSString *)infoHash
                         error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(recheckTorrent(withHash:));

@end

NS_ASSUME_NONNULL_END
