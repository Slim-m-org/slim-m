-- SPDX-License-Identifier: AGPL-3.0-only
-- Space-wide limits on outgoing video, applied by each sender's client. The
-- codec preference is one of auto, software or h264; the bitrate cap is in
-- kbps and 0 means no cap. Only the invariants are CHECKs; the settable range
-- is enforced in Rust so it can move without a migration.
ALTER TABLE space_settings ADD COLUMN video_codec_preference TEXT NOT NULL DEFAULT 'auto'
    CHECK (video_codec_preference IN ('auto', 'software', 'h264'));
ALTER TABLE space_settings ADD COLUMN video_max_bitrate_kbps INTEGER NOT NULL DEFAULT 0
    CHECK (video_max_bitrate_kbps >= 0);
