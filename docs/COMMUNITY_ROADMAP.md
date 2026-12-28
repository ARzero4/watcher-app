# Community roadmap

These are proposed investigation areas. Verify each task in the current revision before labeling it a bug or beginner issue.

| Area | Candidate work | Verification |
| --- | --- | --- |
| Development | Independent local setup and preview data | Clean-machine quickstart |
| UI | Navigation, keyboard shortcuts, accessibility, scaling | Widget and manual tests |
| Playback | Subtitle alignment, seek preview, audio track ordering | Synthetic or permitted test media |
| Synchronization | Room drift correction and buffering behavior | Deterministic timing tests |
| Networking | Local HTTP/HLS/DASH resilience and bounded buffering | Local test fixtures |
| Platforms | Windows, macOS, Linux and Android compatibility | Platform-specific build and smoke tests |
| Packaging | Public community releases without production credentials | Signed/reproducible artifact checks |
| Licensing | Audit original code, vendored libraries and assets | Preserved notices and documented provenance |

The community edition should support local, authorized media and no dependency on private production infrastructure. Preserve the current production application and update channel while developing this path separately.
