# Streaming performance and quality recovery

## Implemented in this patch

- Stream discovery exposes the number of unfinished add-ons. Continue discovery after the first result, preserve an explicit selection, and avoid caching partial results as complete. HTTP and torrent source metadata (filename and size) is preserved for ranking.
- Separate measured source throughput from connection capacity: an origin that cannot fill the connection is not evidence the connection is slow. Probe distinct origins within a bounded budget; avoid treating a budget-limited sample as a definitive source rating. Respect metered connections.
- Auto is the only quality mode. It favors the sharpest sustainable copy the device can decode, keeps Data Saver safeguards, refreshes source discovery every five minutes during playback, and confirms readiness before switching. Candidate checks repeat as speed and sources change; their bounded budget refills every five minutes (12 MiB on desktop, 6 MiB on Android, 1 MiB on metered networks) so a long session can keep assessing later finds without unbounded probing. After a short recovery following a move, it can climb again with 15 seconds buffered.
- The active torrent is eligible for Auto adaptation as well as web copies. Alternative torrents still have to pass a peer-speed and warm-start check before a switch.
- While the player head is visible, keep the existing loaded-ahead / arriving-speed health line visible even when playback is healthy. Keep the timeline's existing loaded segment visible.
- FastLane retries transient plateaus, groups adjacent ranges away from playback demand, and bounds queued disk writes. HLS does not permanently stop increasing concurrency merely because one window was slow.
- Torrent requests can grow from the existing 128-block default for proven fast peers, bounded by peer advertisement and desktop/mobile configuration. Keep streaming piece deadlines, verification, outbound-only networking and no upload. Android gets lower disk concurrency.
- More torrent peers is an opt-in set of additional public trackers, applied only to public torrents. Trackers can see the device's public IP and torrent infohash; private torrents, inbound connections, router forwarding and uploading remain excluded.
- Static poster shelves use a single close glow; animated shelves use a shorter, softer trail.

## Validation and deployment

The client and service must be deployed together. Old clients ignore the new pending field, and new clients tolerate older services. Compare the same titles and same authorized sources before/after; count source discovery completion and resolution distribution, rather than treating every unavailable 4K copy as a player bug.

Local Windows results: 32 torrent helper tests passed; 184 service tests passed; two release-script checks could not run Bash under the sandbox. Targeted pending-source tests passed. Flutter UI/runtime tests are blocked by the installed SDK lockfile permission. Use the manual Streaming performance workflow for desktop test verification; it is not evidence of physical device performance.

| Platform | Shared behavior | Additional checks |
| --- | --- | --- |
| Windows x64 | HTTP, playlist and torrent adaptation | LAN, Wi-Fi, NTFS, VPN/proxy, decoder and no-disk curl baseline |
| macOS ARM64 and Intel | Same shared Dart and Rust logic | Network transitions, APFS, hardware decoder, signed packaging and sleep/resume |
| Linux x64 | Same shared Dart and Rust logic | ext4, different distributions and drivers, suspend/resume |
| Android ARM64 | Same core, tighter disk/request budgets | Metered Wi-Fi and cellular, low RAM, temperature and battery, background/foreground, storage permission, hardware decode |
| iOS | No supported target in this project | Separate build, sandbox and networking feasibility; not covered by this patch |

### Acceptance matrix

On authorized synthetic files / public test torrents, test 10, 50, 100, 300, 1000 Mbps where hardware permits, RTT 10/50/150 ms, loss 0/1%, cold and warm caches. Run three repetitions on each platform, comparing identical origin, bytes, network, disk and playback position. Capture median and worst startup time, rebuffer seconds per playback hour, time to stable quality, peak RAM, verified useful bytes/sec, duplicate bytes, disk queue, CPU, and mobile thermal/battery trend.
- For HTTP an unrestricted range-capable origin, aim for at least 90% of the same-device native HTTP baseline with adequate demand; never force saturation when the playback buffer is full.
- Test 206/Content-Range correctness, ignored Range (200), HTTPS redirects within policy, 429/503 Retry-After, expiring tokens, HLS/DASH manifest and audio variants, seeks while prefetching and cancellation.
- Test fast/slow advertised peers and mixed swarms, hash verification, piece deadlines, no upload, disconnects and Android storage pressure. Compare verified useful throughput with an equivalent outbound-only configuration, not a seeding client.
- Test slow 4K provider beside fast 720p provider; late 1080p/4K results must appear during healthy playback, Auto must upgrade only once a source is ready, and Data Saver remains capped.
- No regression in baseline startup/rebuffers; no out-of-memory, unbounded prefetch or rate-limit escalation. Exact thresholds should be established with baseline measurements before release.

## Further optimization (benchmark before shipping)

1. Baseline connection negotiation and range throughput for each origin; compare 1/2/4/8 concurrency with native curl and actual negotiated HTTP protocol. Normalize useful bytes, including cache and disk overhead. HTTP/2/3 can multiplex but are not automatically better than HTTP/1.1 parallel connections; honor server limits and fallbacks. See https://curl.se/libcurl/c/CURLMOPT_PIPELINING.html and https://curl.se/libcurl/c/CURLOPT_HTTP_VERSION.html.
2. If the existing Dart transport remains the bottleneck, prototype a shared native transport with per-origin connection reuse, dynamic byte/request budgets, HTTP/2 and optional HTTP/3, cancellation, validated ranges and tested CA/proxy integration. Compare rather than replace blindly. Do not bypass certificates, host allowlists, authentication or rate limits.
3. Global demand-first scheduler across HTTP/playlist/torrent: reserve resources for playback, limit background discovery/downloads and use backpressure on disk. Measure useful delivery not downloaded duplicates. Adapt to mobile network capabilities, not only transport type (https://developer.android.com/develop/connectivity/network-ops/reading-network-state).
4. Benchmark torrent DHT warm start/cache with expiry and privacy, peer selection and request window; consider an alternative native engine only if it improves the equivalent policy and packaging on every supported target. No inbound port opening or upload change is included. A swarm may be slower than a line because the peers do not offer sufficient capacity.
5. Roll out behind a feature flag with before/after diagnostics, opt-in telemetry that omits source URLs and tokens, and rollback. Repeat the same measurements on a real phone and each desktop target. Full-line usage and availability of high-quality copies depend on source and network; cannot be promised by client changes alone.


## Follow-up implementation and measurements

- A parallel speed probe now waits for a valid first 206 Content-Range before opening other ranges, verifies each range/total, and limits its byte count. HTTP 200 uses one bounded connection; its result is only a lower bound. Metered quick tests use one origin. Tests cover ignored and malformed ranges.
- After a player has been buffering for three seconds, the download queue gives playback priority. Proven range-resumable file downloads stop at their checkpoint and resume five seconds after playback recovers; queue entries remain queued, never user-paused. Multiple players must all recover. Active non-resumable and torrent jobs are intentionally not interrupted (the latter may share the playing helper session).
- Native curl comparison: `python tool/benchmark_http.py --mib 8 --workers 1 2 4 8 --repeat 2`. This uses a local synthetic range server (2 MiB/s per connection, 40 ms response delay), no public traffic or disk writes. The same script supports an explicitly authorized HTTPS file via `--url`, requests HTTP/2 and HTTP/3 only if installed curl supports them, reports actual negotiated versions and refuses inaccurate ranges or redirects. Use a file with at least the selected size and observe provider request limits.
- Windows measured range-delivery results (Mbps, two trials): one connection 16.64/16.68, two 33.11/33.21, four 65.09/65.65, eight 126.46/125.19. These results document the native baseline for an artificial per-connection cap, not Watcher's real internet throughput. Windows inbox curl lacks HTTP/2 and HTTP/3 features.
- Android ARM64 native helper: `cargo ndk -t arm64-v8a -P 24 check --locked --offline --lib` in torrent/ passed using NDK 28.2.13676358. This checks compilation, not linking, installation or physical-device runtime. ADB could not start its daemon in this environment; an Android debug package build + library inclusion check is now in the manual workflow.
- Dart analyzer passed on the new download scheduler and range probe code (info-level lint notices only). Flutter runtime tests and fresh app builds still need an accessible SDK lockfile.
- Native H2/H3 transport integration remains benchmark-gated: current Dart transport is H1.1; current Rust lock does not include h2/h3/quinn. Do not add a new dependency or replace the shipping transport without measuring the native baseline against the real app, auditing trust/proxy behavior and running all target builds.
- Do not turn on librqbit's default DHT persistence blindly: it stores the peer store and reuses the port/node identity, not just bootstrap routing entries. Preserve the current ephemeral read-only DHT; evaluate an expiring routing-only cache separately with privacy and outbound-only regression tests.


### Windows packaging follow-up
A separate writable Flutter SDK copy in the workspace resolved the original SDK cache lock permission. The Windows release build and optimized torrent executable built successfully. Focused Flutter run: 116 tests passed (net speed, auto climb, shelf appearance, download scheduler and lane throughput). Synthetic Watcher lane: 247 Mbps versus 31 Mbps on one capped connection; 12 connections maximum in that scenario. Two mirrors: 198 Mbps versus 133 Mbps on one host. These are test-fixture results, not real internet-provider benchmarks. Native Windows packaging checked all imported DLLs. Fresh outputs: dist/windows/Watcher-windows.zip and dist/windows/Watcher-windows-setup.exe (unsigned local test build). The installer was attempted, but the restricted execution environment denied a destination file rename, exit 5, and the installer rolled back. Manual installation outside the restricted shell is required. Server deployment and physical-device tests remain outstanding.

### Android packaging follow-up (builds only)
All ARM64, ARMv7 and x86-64 native torrent helpers were rebuilt in the Android optimized profile. The workspace-local Flutter SDK and Gradle cache were used without network benchmarking. The first APK attempt encountered a stale test-only Java plugin registration; the generated registry was corrected for release compilation. Split APKs were written and verified after a concurrent universal packaging worker ran out of memory; the universal was built separately with reduced Gradle worker concurrency. All four APKs in `dist/android-build` are complete: ZIP integrity, expected ABIs, libflutter/libapp/libmpv/libwatcher_torrent inclusion, current stripped torrent helper bytes, and APK signing certificate matching the previous release verified. They have not been published or tested on a physical Android device. A generated JVM heap dump was removed without inspecting its contents. Linux Docker/WSL are denied in this restricted Windows environment; GitHub CLI authentication is invalid, so fresh macOS and Linux packages require a functioning runner. Existing old remote/local releases were not substituted.
