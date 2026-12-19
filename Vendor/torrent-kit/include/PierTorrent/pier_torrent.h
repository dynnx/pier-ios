// Plays torrents over a local web address.
//
// Text goes in and out as UTF-8 JSON. Every function that returns `char *` answers
//     {"ok":true,"value":...}   or   {"ok":false,"code":"...","error":"..."}
// and the text has to be given back with pier_torrent_free_string(). `error` can be
// shown to people. `code` is one of: bad_request, bad_link, not_running, not_found,
// no_peers, no_space, no_video, episode_not_found, cancelled, timed_out, failed.
//
// All functions may be called from any thread and at the same time, but they wait
// until the work is done (add: up to a minute), so never call them on the main thread.
//
// The full description of the JSON is in README.md.

#ifndef PIER_TORRENT_H
#define PIER_TORRENT_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__clang__)
#pragma clang assume_nonnull begin
#endif

/// {"cacheDir":"/path", "maxCacheBytes":…, "uploadLimit":…, "downloadLimit":…, "maxPeers":…,
/// "dht":…, "allowInbound":…, "idlePauseSeconds":…}; only cacheDir is required.
/// Value: {"port":…}. While it runs already, only the port comes back.
char *pier_torrent_start(const char *options_json);

/// Stops everything. What was downloaded stays in the cache. Value: null.
char *pier_torrent_stop(void);

bool pier_torrent_is_running(void);

/// Call it whenever the app comes back to the front. Looks whether the local server
/// still answers and starts everything again if not, on the same port if it is free.
/// Value: {"port":…,"portChanged":…,"restarted":…}.
char *pier_torrent_revive(void);

/// {"link":"magnet:… or a 40 digit info hash", "trackers":[…], "fileIdx":…, "filename":…,
/// "season":…, "episode":…, "timeoutSeconds":…, "requestId":"…"}; only link is required.
/// Value: {"infoHash":…,"name":…,"files":[{"idx":…,"name":…,"length":…}],"fileIdx":…,"streamUrl":…}.
char *pier_torrent_add(const char *request_json);

/// Ends a pier_torrent_add() that another thread waits for. Value: whether there was one.
char *pier_torrent_cancel_add(const char *request_id);

/// Value: {"infoHash":…,"state":"starting|live|finished|paused|error","error":…,"peers":…,
/// "seeders":…,"peersKnown":…,"downloadSpeed":…,"uploadSpeed":…,"fileIdx":…,"downloaded":…,
/// "total":…,"progress":…,"fetched":…,"readers":…}. Speeds are bytes per second.
char *pier_torrent_stats(const char *info_hash);

/// The address of a file, with the port of now. A negative number means the file
/// that was chosen last. Value: the address.
char *pier_torrent_stream_url(const char *info_hash, int64_t file_idx);

/// Stops all network use of one torrent. A request to its address starts it again.
char *pier_torrent_pause(const char *info_hash);
char *pier_torrent_resume(const char *info_hash);

/// Closes a torrent. Without delete_files it opens again quickly later.
char *pier_torrent_remove(const char *info_hash, bool delete_files);

/// Deletes the torrents that were not used for the longest time until the cache fits
/// into max_bytes (negative: the limit from start). Never one that plays.
/// Value: {"cacheBytes":…,"freedBytes":…,"removed":…}.
char *pier_torrent_sweep(int64_t max_bytes);

/// Value: the version of this library.
char *pier_torrent_version(void);

void pier_torrent_free_string(char *_Nullable text);

#if defined(__clang__)
#pragma clang assume_nonnull end
#endif

#ifdef __cplusplus
}
#endif

#endif
