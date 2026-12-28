# Third-party review (release prerequisite)

Proposed licensing of original Watcher code is MIT OR Apache-2.0; third-party materials retain their own terms.

- `torrent/vendor/librqbit` and `torrent/vendor/librqbit-dht` declare Apache-2.0 in their 9.1.0 manifests and identify https://github.com/ikatson/rqbit as upstream. Matching upstream notices/license text and local modifications must be verified and restored; do not relicense this vendor code as MIT.
- Anime4K shader license exists at `assets/shaders/anime4k/LICENSE`; preserve it and verify asset-level provenance.
- Native media engine and FFmpeg/mpv distribution, their linked libraries, and generated app packages require their own notice/source and build-option review.
- Audit brand graphics, demo assets, metadata and media access permissions; exclude unauthorized media and private production service data from public release artifacts.
- Document independent demo setup and release checks before making community packages available.
