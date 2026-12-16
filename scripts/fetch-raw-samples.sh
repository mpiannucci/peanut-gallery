#!/bin/sh
# Downloads Nikon D-series NEF samples from raw.pixls.us (CC0) for RawSampleTests.
# Those tests are skipped when the samples are absent.
set -eu
dest="$(cd "$(dirname "$0")/.." && pwd)/PeanutGalleryTests/RawSamples"
mkdir -p "$dest"
base="https://raw.pixls.us/data/Nikon"
fetch() { [ -s "$dest/$1" ] || curl -fL --progress-bar -o "$dest/$1" "$base/$2"; }
fetch D40.NEF "D40/DSC_1842.NEF"
fetch D750.NEF "D750/compressed_12_bit.NEF"
fetch D500.NEF "D500/Nikon_D500_RAWL_12bit_Compressed.NEF"
fetch D3500.NEF "D3500/DSC_0043.NEF"
fetch D7200.NEF "D7200/DSC_0977.NEF"
