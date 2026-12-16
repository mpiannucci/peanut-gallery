# Peanut Gallery — Product & Technical Specification

## 1. Overview & Vision

**Peanut Gallery** is an offline-first iPhone & iPad photography staging, rapid culling, and selective export app built for DSLR and mirrorless photographers who import high-volume shoots from USB-C SD card readers.

### The Problem
- **Apple Photos** imports everything directly into the Camera Roll, immediately triggering iCloud Photos / Google Photos backups of hundreds of out-of-focus or in-between burst shots.
- **Lightroom Mobile** is subscription-based, cloud-first, and heavyweight for hobbyists who simply want to rapidly cull a shoot, recover storage from discarded RAWs, make light adjustments, and export winners.

### The Solution
Peanut Gallery acts as a fast, local staging area between an SD card and your Camera Roll:
1. Import shoots from an SD card (or Files) into isolated **Sessions** without touching the Camera Roll.
2. Rapidly triage shots using **Tinder-style swipe controls** with instant RAW previews and 100% focus-check zoom.
3. Keep discarded photos staged briefly until you trigger **manual garbage collection** to reclaim gigabytes of storage (especially valuable for large `.NEF` / RAW files).
4. Export only your keepers (as full-res JPEG or original RAW) to the Camera Roll or iOS Share Sheet.

### Design Principles
- **TestFlight & App Store Ready:** Built for personal use first, but architected and designed as a clean, universal photography utility—never hard-coded to a single sport, user, or camera brand (while ensuring rock-solid compatibility with Nikon D-series `.NEF` and `.JPG` workflows).
- **100% Offline & Private:** No accounts, no cloud sync, no network requirements.
- **Speed First:** Culling 400+ RAW frames must feel instantaneous (60/120fps).

---

## 2. Platform & Technical Architecture

- **Deployment Target:** iOS 18.0+ / iPadOS 18.0+ (Universal iPhone & iPad)
- **Language & Frameworks:** Swift 6, SwiftUI, SwiftData, Core Image (`CIRAWFilter`, `CIFilter`), ImageIO (`CGImageSource`), Photos (`PHPhotoLibrary`), UniformTypeIdentifiers, Vision (for M2/M3 on-device intelligence)
- **Dependencies:** Native Apple frameworks only (zero unnecessary third-party packages).

### Storage & File Hygiene (Critical)
- Imported media files live on disk inside the app's sandbox:
  `Application Support/PeanutGallery/Sessions/<session-uuid>/`
- **Exclude from iCloud Backup:** Every session directory and the parent `Sessions` directory **must** have `URLResourceValues.isExcludedFromBackup = true` so gigabytes of staged RAW files never bloat the user's iCloud Device Backup.
- Thumbnail caches live in `Library/Caches/PeanutGallery/Thumbnails/` so iOS can purge them safely if needed and Peanut Gallery can regenerate them on demand.

### Data Model (SwiftData — Future-Proofed for M2 & M3)

#### `ImportSession`
- `id: UUID`
- `title: String` — Defaults to EXIF capture date (or date range, e.g., `Dec 16, 2026`), user-editable.
- `createdAt: Date`
- `sourceFolderName: String?`
- `shots: [Shot]` — Cascade delete (always paired with deleting the session directory on disk).
- Derived metrics:
  - Counts for `unreviewed`, `kept`, `discarded`
  - `totalBytesOnDisk: Int64`
  - `reclaimableDiscardedBytes: Int64`
  - `unexportedKeptCount: Int`
  - Cover shot (first `kept` shot by `sortOrder`, falling back to first shot)

#### `Shot`
- `id: UUID`
- `session: ImportSession`
- `baseName: String` — Filename stem (e.g., `DSC_0042`) used for RAW+JPEG pairing.
- `primaryFileName: String` — Relative filename in session directory (prefers RAW when paired).
- `pairedJpegFileName: String?` — Optional companion JPEG when importing `RAW+JPEG` pairs.
- `mediaKind: MediaKind` — `.raw`, `.jpeg`, `.heic`, `.rawPlusJpeg`
- `status: TriageStatus` — `.unreviewed`, `.kept`, `.discarded`
- `fileSizeBytes: Int64` — Combined on-disk size of primary (+ paired) files.
- `fingerprint: String` — Deduplication key derived from original filename stem, file size, and EXIF capture timestamp (or file creation date fallback).
- `capturedAt: Date?`
- `cameraModel: String?`
- `exifSummary: String?` — Concise readable strip, e.g. `1/2000s • f/5.6 • ISO 400`
- `pixelWidth: Int?`, `pixelHeight: Int?`
- `exportedAt: Date?`
- `sortOrder: Int` — Sorted chronologically by `capturedAt`, then `baseName`.
- `editRecipeData: Data?` — Reserved (`nil` in Milestone 1); stores JSON-encoded non-destructive `EditRecipe` in Milestone 2.

### Two-Tier Image Pipeline (Performance Requirement)
Decoding full-resolution DSLR RAWs on every swipe will cause frame drops. The image loader must separate preview rendering from full-resolution decoding:
1. **Tier 1 — Swipe Deck & Grid Previews:**
   - Extract embedded JPEG previews / downsampled thumbnails using `CGImageSourceCreateThumbnailAtIndex` (fast path for Nikon `.NEF` and other RAW formats without full demosaicing).
   - Cache decoded thumbnails in memory (`NSCache` bounded by cost) + lightweight disk cache.
   - Pre-warm the next 3 upcoming cards and previous 1 card while culling so swipes run smoothly at 60/120fps.
2. **Tier 2 — 100% Focus-Check Zoom & Export:**
   - Decode full-resolution image via `CIRAWFilter` (for RAW) or `CGImageSource` (for JPEG/HEIC) on demand when the user pinches/double-taps to verify sharpness, or during full-resolution JPEG export.

---

## 3. Milestone 1 — Culling Prototype (MVP — Build Now)

Milestone 1 delivers the complete end-to-end offline workflow: **Import → Cull → Garbage Collect → Export**.

### Supported Formats
- **RAW:** All Apple-supported RAW formats via `UTType.rawImage` and common extensions (`.nef`, `.arw`, `.cr2`, `.cr3`, `.raf`, `.orf`, `.rw2`, `.dng`, `.pef`, `.srw`) — with Nikon D-series `.NEF` explicitly verified.
- **Standard Stills:** `.jpg`, `.jpeg`, `.heic`, `.heif`, `.png`

### Screen 1: Sessions Home
- Adaptive layout: clean card list on iPhone; multi-column grid or split navigation on iPad.
- Header shows total staged storage across all sessions (e.g., `6.4 GB staged`).
- Each Session card shows:
  - Cover thumbnail
  - Editable session title & date
  - Shot breakdown (`18 Kept • 292 Discarded • 14 Left`)
  - Storage footprint (`4.1 GB`)
- Primary **`+ Import`** button launches the iOS Files folder/file picker (`.fileImporter`, allowing both folder selection such as `DCIM/100NIKON` and multi-file selection).
- Empty state guides the user to plug in a USB-C SD card reader and tap Import.

### Screen 2: Import Flow
- Accesses security-scoped URLs cleanly (`startAccessingSecurityScopedResource` / `stopAccessingSecurityScopedResource`).
- Recursively enumerates supported image files inside the selected folder (ignoring hidden files like `._*` and non-image files).
- **RAW+JPEG Pairing:** Automatically pairs files in the same directory sharing a case-insensitive filename stem (e.g., `DSC_0042.NEF` + `DSC_0042.JPG`) into a single `Shot`.
- **Smart Deduplication:** Checks candidate fingerprints against existing sessions and displays a pre-import sheet:
  - Editable session name (pre-filled from EXIF date)
  - Summary: *"Found 324 new shots (4.2 GB) — skipping 88 already imported"* (plus toggle to import duplicates if the user explicitly wants to)
  - Confirm **Import** action
- **Copy Progress & Resilience:**
  - Streams file copies off the main actor with progress (`copied / total`, bytes copied) and a **Cancel** button.
  - Reads EXIF metadata (`capturedAt`, `cameraModel`, exposure/aperture/ISO, dimensions) during import.
  - **Mid-import unplug resilience:** If the USB-C SD card reader is disconnected or a file read fails mid-import, commit all cleanly copied shots into the session, remove any half-written temp file, and show a clear non-fatal summary of skipped/failed files.

### Screen 3: Session Workspace (Grid & Management)
- Segmented filter control: `Unreviewed` | `Kept` | `Discarded` | `All`.
- Prominent **`Cull (N remaining)`** (or **`Start Culling`**) primary button whenever unreviewed shots exist.
- Responsive thumbnail grid displaying:
  - Status badges (Kept checkmark, Discarded indicator, Exported checkmark)
  - Format pill (`NEF`, `RAW`, `RAW+JPG`)
- Tapping any grid thumbnail opens the Culling Deck starting at that photo (filtered to the active tab or full session), and context menu allows quick Keep / Discard / Export actions—including rescuing a photo from `Discarded` back to `Kept` before purging.
- Session Management Actions:
  - **Rename Session**
  - **Export Kept:**
    - Export all `Kept` shots (or a manual multi-selection) to **Camera Roll** (`PHPhotoLibrary`, handling `.addOnly` authorization cleanly) or via the **iOS Share Sheet**.
    - Format choice when RAW shots are included:
      - **JPEG (Full Resolution)** *(default)* — Renders full-resolution high-quality JPEG via `CIRAWFilter` (or uses paired JPEG if user prefers; preserve EXIF/capture date metadata on exported JPEG).
      - **Original File** — Exports the original `.NEF`/RAW (or original JPEG/HEIC).
    - Records `exportedAt` on successfully exported shots and displays an exported badge.
  - **Purge Discarded (Manual Garbage Collection):**
    - Button clearly indicates reclaimable storage, e.g., `Purge Discarded (292 • 3.6 GB)`.
    - Confirmation alert stating the exact file count and storage to be freed.
    - Permanently deletes the underlying files from disk, removes those `Shot` records, cleans up thumbnails, and updates session & global storage totals immediately.
  - **Delete Session:**
    - Deletes all files and database records for the session.
    - Explicitly warns the user if any `Kept` shots have not yet been exported (`exportedAt == nil`).

### Screen 4: Tinder-Style Culling Deck
- Full-bleed darkroom background (pure black / deep charcoal) so photography takes center stage.
- **Swipe Gestures:**
  - **Swipe Right → Keep:** Smooth card translation + slight rotation + subtle green edge glow/badge + crisp haptic feedback.
  - **Swipe Left → Discard:** Smooth card translation + subtle red/amber edge glow/badge + distinct haptic feedback.
  - Velocity and threshold tuning so intentional flicks feel snappy while small accidental drags spring back cleanly.
- **100% Focus-Check Zoom:**
  - Double-tap or pinch-to-zoom smoothly scales up to 100%+ and loads the Tier-2 full-resolution image so the user can check critical focus on eyes/surfers/subjects.
  - **Gesture lock:** While zoomed in (`scale > 1.01`), swipe-to-keep/discard is disabled so panning across the frame never triggers an accidental triage decision. Double-tap resets to fit.
- **Multi-Step Undo:**
  - Restores the most recently triaged card back onto the top of the deck, reverts its previous `TriageStatus`, and fires a light haptic.
- **Minimal Toggleable HUD (Tap photo to show/hide):**
  - Top bar: Close/Back button, progress counter (`42 / 324`), filename + format badge (`NEF`, `JPG`, `NEF+JPG`), concise EXIF strip (`1/2000s • f/5.6 • ISO 400`).
  - Bottom thumb-zone bar: **Discard**, **Undo**, and **Keep** buttons for comfortable one-handed phone use and landscape iPad ergonomics.
- **iPad Keyboard Shortcuts:**
  - `→` or `K` = Keep
  - `←` or `X` = Discard
  - `Z` or `⌘Z` = Undo
  - `Space` = Toggle 100% focus-check zoom
- **End-of-Deck Summary Card:**
  - When all `Unreviewed` shots in the session have been triaged, display a clean summary screen showing `Kept` count, `Discarded` count + reclaimable GB, and one-tap buttons for **Export Keepers**, **Purge Discarded**, or **Back to Session**.

---

## 4. Milestone 2 — Lightweight Non-Destructive Editor (Follow-Up)

*Do not implement the editor UI in Milestone 1, but keep the `Shot.editRecipeData` hook and Core Image export pipeline structured so Milestone 2 slots in cleanly.*

Planned capabilities:
- **Straighten & Crop:** Precision angle dial, aspect ratio presets (`Original`, `4:5`, `16:9`, `1:1`), and one-tap **Auto-Horizon** using Apple Vision (`VNDetectHorizonRequest`).
- **Core Outdoor-Lighting Controls:** Exposure, Highlights, Shadows, Contrast, White Balance (Temperature & Tint), Vibrance.
- **Non-Destructive Recipes:** Stored as lightweight JSON on `Shot.editRecipeData` and rendered via Metal-backed `CIRAWFilter` + `CIFilter` pipeline on JPEG export.
- **Copy / Paste Edits:** Copy an edit recipe from one keeper and batch-apply it across selected keepers shot in the same lighting session.

---

## 5. Milestone 3 — TestFlight & Power-User Enhancements (Future)

- **Automatic Garbage Collection:** Optional per-app retention setting (e.g., auto-purge `Discarded` files after 7 / 14 / 30 days) with clear visual countdown badges.
- **Burst / Sequence Grouping:** Group high-speed bursts captured within ~1–2 seconds for rapid sequence scrubbing or batch-discarding a missed wave/action sequence.
- **On-Device AI Focus / Sharpness Assist:** Leverage iOS 18+ Vision / on-device ML scoring to flag blurry/missed-focus frames or highlight sharpest frame in a burst.
- **Direct "Cull-on-Card" Mode:** Optional mode to browse directly off a plugged-in USB-C SD card and copy only `Kept` shots to device storage.
- **TestFlight Polish:** Polished app icon, onboarding tips, storage diagnostics, and beta feedback workflow.

---

## 6. Milestone 1 Acceptance Criteria & Verification

1. **Clean Build:** Universal iOS 18+ / iPadOS 18+ Xcode project builds with zero errors and minimal warnings for both iPhone and iPad simulators.
2. **Unit Tests Pass:** Automated tests covering:
   - RAW+JPEG pairing (`DSC_0042.NEF` + `DSC_0042.JPG`) and case-insensitive extension matching
   - Deduplication fingerprinting across sessions
   - Mid-import error/cancellation resilience and `isExcludedFromBackup` verification
   - Triage state transitions (`unreviewed` → `kept`/`discarded`) and multi-step Undo
   - Manual Garbage Collection (verifying files are physically removed from disk and storage totals recalculate accurately)
   - RAW/JPEG export pipeline and EXIF metadata parsing
3. **End-to-End Simulator Verification:**
   - Verified full flow on iOS Simulator (import folder of sample images → inspect session grid & storage stats → swipe keep/discard/undo/100% zoom → purge discarded & verify storage drops → export kept shots).
