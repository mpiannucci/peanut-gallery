# peanut-gallery


An offline iPhone and iPad app for culling camera shoots before they reach your Camera Roll. See [SPEC.md](SPEC.md). Milestone 1 (import, cull, purge, export) is implemented.

## Development

Open `PeanutGallery.xcodeproj` (iOS 18+, no dependencies). New files in `PeanutGallery/` and `PeanutGalleryTests/` join their targets automatically.

```sh
scripts/fetch-raw-samples.sh   # optional: real Nikon NEFs for RawSampleTests (about 95 MB)
xcodebuild test -project PeanutGallery.xcodeproj -scheme PeanutGallery \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```
