# RFP: Immich Apple TV Photo Slideshow Application

App Name :TBD

Document version: v1.3
Date: 2026-12-24
Status: Final — all open items in Section 10 resolved; v1.1 added the Tailscale network environment; v1.2 corrects the Immich API usage and the hardware/OS targets; v1.3 confirms Immich v3.4.3 and tvOS 26

---

## 1. Background & Purpose

The developer is a self-hoster of an Immich server and wants to continuously display their own Immich photo library on a living-room Apple TV. Existing solutions on the market (Immich Viewer, Immich Gallery, Show for Immich, immichSlides, etc.) are all independently developed third-party apps with drawbacks: unsuitable interfaces, paywalled features, or lack of language support. The developer prefers single-purpose, minimal tools and has the skills to build one, so this project will develop a custom tvOS application.

**Purpose:** Build a tvOS app that does only "photo slideshow," connecting directly to the developer's own Immich server, so the Apple TV can run persistently as a living-room digital photo frame.

## 2. Scope

### 2.1 In Scope
- Native tvOS application (Swift + SwiftUI)
- Connection to a single self-hosted Immich server
- API key authentication
- Browsing the album list and selecting one or more albums
- Full-screen photo slideshow: fixed-interval transitions, sequential/shuffled playback
- Basic slideshow settings (interval, shuffle on/off, capture-date overlay, portrait-photo display mode)

### 2.2 Out of Scope
- Uploading, deleting, or editing any photos (read-only client)
- Video playback (may be added in the future, but not in this version)
- Multi-server / multi-account
- People recognition browsing, map view, smart search
- App Store distribution planning (deployment method unrestricted; see 2.3)
- Any built-in VPN or mesh-networking features (network layer delegated to Tailscale; see Section 3)

### 2.3 Deployment
Unrestricted: primarily self-install via a developer account for personal use. A paid Apple Developer account is assumed, since installs from a free account expire after 7 days. Source code retains the possibility of being published or distributed later, but no development effort is spent on App Store requirements (review, privacy policy, localization).

## 3. Network Environment: Tailscale

Both the developer's Immich server and the Apple TV reside on a Tailscale network (tailnet):

- The Apple TV joins the tailnet via the official Tailscale tvOS app (on the App Store, requires tvOS 17+)
- The Immich server (NAS/host) is also a tailnet node
- The app connects to Immich via its Tailscale address (100.x.x.x) or MagicDNS name; a publicly reachable HTTPS domain for Immich is NOT required
- Remote scenarios (Apple TV and server on different physical networks) work within the same tailnet with no special handling in the app

**Impact on requirements:**
- Transport encryption is handled by the Tailscale (WireGuard) layer; the app-to-Immich connection may be plain HTTP over the tailnet. App-layer HTTPS is not a mandatory requirement.
- tvOS blocks plain HTTP by default, and the server address is user-entered, so the app needs an App Transport Security exception (`NSAllowsArbitraryLoads`) in Info.plist.
- FR-1.5 (self-signed certificates) is downgraded to Could: unless the developer separately installs a reverse proxy providing HTTPS on the server, this requirement does not apply.

## 4. Target Users & Usage Scenarios

- **Users:** The developer and household members (non-technical)
- **Scenario A:** Evening living-room standby, cycling through family photos
- **Scenario B:** Quickly picking an album to show when guests visit
- **Scenario C:** Taking the Apple TV elsewhere (on a network with another tailnet node) and remotely streaming from the home server
- **Core experience:** Open app → pick album → slideshow starts, never touching a phone or computer; long-running playback stays stable, no crashes, no overheating

## 5. Functional Requirements

### 5.1 Server Connection (FR-1)
| ID | Requirement | Priority |
|---|---|---|
| FR-1.1 | User can enter the server URL, supporting both IP and MagicDNS formats (e.g., `http://192.168.1.x:2283`, `http://100.x.x.x:2283`, `http://immich.tailnet-name.ts.net:2283`) | Must |
| FR-1.2 | User can authenticate with an Immich API key (`x-api-key` header). The app supports API key ONLY; no username/password login | Must |
| FR-1.3 | A connection-test button with clear success/failure feedback; it must verify both server reachability and API key validity (see Section 7) | Must |
| FR-1.4 | Connection info stored on-device (API key in Keychain); no re-entry after restart | Must |
| FR-1.5 | HTTPS server connection supported (including self-signed certificate bypass option with explicit risk warning) — per Section 3, priority is Could | Could |
| FR-1.6 | On connection failure, error messages distinguish between "host not found" (Tailscale down / DNS failure) and "connected but authentication failed" (API key issue) to aid troubleshooting | Should |

### 5.2 Album Browsing & Selection (FR-2)
| ID | Requirement | Priority |
|---|---|---|
| FR-2.1 | List albums visible to the user (with names and cover thumbnails) | Must |
| FR-2.2 | Support selecting multiple albums merged into one slideshow | Should |
| FR-2.3 | Remember the last selection; resume playback on next launch | Should |
| FR-2.4 | Only photos are included in the slideshow; videos in an album are skipped | Must |

### 5.3 Slideshow Playback (FR-3) — Core Feature
| ID | Requirement | Priority |
|---|---|---|
| FR-3.1 | Full-screen photo display with automatic transitions at a configurable interval (3 seconds – 5 minutes) | Must |
| FR-3.2 | Playback order: sequential / shuffled (configurable, default shuffled) | Must |
| FR-3.3 | Shuffled mode avoids repeats within one pass; reshuffles after a full cycle | Should |
| FR-3.4 | Remote control: pause/resume, left/right for manual prev/next | Must |
| FR-3.5 | Optional capture-date (EXIF) overlay, toggleable; its position shifts periodically to reduce burn-in | Should |
| FR-3.6 | Long-running playback (8+ hours) without crashes or unbounded memory growth | Must |
| FR-3.7 | On temporary network loss during playback, show a notice and auto-retry; resume when connectivity returns | Should |
| FR-3.8 | Portrait-photo display mode manually configurable by the user: centered with black bars, or side-by-side collage (two portraits per screen, scaled to fit without cropping; remaining space stays black). In collage mode, a portrait with no partner is shown alone, centered with black bars | Should |
| FR-3.9 | Screensaver and display sleep are disabled while the slideshow is playing, and restored when it is paused or exited | Must |

### 5.4 Thumbnails & Image Quality (FR-4)
| ID | Requirement | Priority |
|---|---|---|
| FR-4.1 | Preload the next photo so transitions have no visible blank wait | Must |
| FR-4.2 | Quality option: preview tier (low bandwidth, fast transitions) or original | Should |
| FR-4.3 | Portrait photos displayed per FR-3.8 settings, never force-cropped or distorted | Must |

### 5.5 Settings UI (FR-5)
| ID | Requirement | Priority |
|---|---|---|
| FR-5.1 | Interval, sequential/shuffled, date overlay toggle, portrait display mode, and image quality consolidated in a single settings page | Must |
| FR-5.2 | Settings take effect immediately without app restart | Should |

## 6. Non-Functional Requirements

| Category | Requirement |
|---|---|
| Privacy | Photos travel only between the user's own server and the Apple TV; zero telemetry and no third-party network requests (excluding the user-configured Immich server; Tailscale app system-level traffic is out of scope) |
| Security | API key stored in Keychain; full key never displayed in plaintext in the app; the key is created with only the permissions listed in Section 7 |
| Performance | Cold start to slideshow start ≤ 5 seconds (direct tailnet connection); at a 5-second transition interval, playback never stalls due to download timeouts |
| Memory | Stable on Apple TV 4K (1st gen); image decoding uses thumbnail/downsampling strategies so batches of originals never sit decoded in memory |
| Compatibility | **Minimum tvOS 26**, which is also the development and test target; target hardware: Apple TV 4K, all generations |
| Language | UI: Traditional Chinese (sole language for v1) |

## 7. Technical Architecture

- **Platform/Language:** tvOS, Swift, SwiftUI
- **Minimum OS:** tvOS 26 (also the development and test target)
- **Networking:** URLSession + async/await; Codable for JSON; no in-app VPN — relies on the system-level Tailscale app
- **Immich server version:** pinned to v3.4.3 (the version the developer's server runs). Minimum v3.2.0, which introduced the `filter` and `cursor` search fields used below
- **Immich API endpoints used** (base `{server}/api`; all except ping authenticated via `x-api-key` header):
  - `GET /server/ping` — connection test, step 1: reachability only (this endpoint does not check the API key)
  - `GET /albums` — album list; also connection test, step 2: verifies the API key
  - `POST /search/metadata` — photos in the selected album(s): `filter.albumIds.any` = selected album IDs, `filter.type.eq` = `IMAGE`, `withExif` = true for the capture date, `size` up to 1000; follow `nextCursor` until null. (`GET /albums/{id}` returns album details only, not its photos)
  - `GET /assets/{id}/thumbnail?size=preview` — slideshow image; `size=thumbnail` for album covers (`albumThumbnailAssetId`)
  - `GET /assets/{id}/original` — original file (when quality is set to "original")
  - Reference: https://api.immich.app; re-check these endpoints before upgrading the server to a new major version
- **API key permissions:** `album.read`, `asset.read`, `asset.view`, plus `asset.download` for original quality; no write permissions
- **Caching strategy:** URLCache / NSCache for preview images; preload the next 1–2 photos during playback
- **Playback loop:** Swift `Task` with cancellation to avoid timer leaks and state races

## 8. Acceptance Criteria

1. Entering the tailnet Immich server address (Tailscale IP or MagicDNS name) and API key passes the connection test; a wrong API key fails it with an authentication error distinct from "host not found"
2. With an album of 500+ photos selected, the slideshow runs continuously for 8 hours: no crashes, no screensaver interruption, stable memory curve (verified with Xcode Instruments)
3. Shuffled mode completes a full pass with no repeats, then reshuffles
4. Remote control can pause and manually navigate; response within 1 second
5. After a temporary network outage (e.g., Tailscale disconnect/reconnect), playback resumes automatically (Should-tier; record actual behavior at acceptance)
6. No app-layer outbound connections other than the user's server (Tailscale system-level traffic excluded; verified via private DNS / packet capture)
7. Both portrait display modes (centered black bars / side-by-side collage) switchable from the settings page and applied immediately

## 9. Milestones

| Phase | Content |
|---|---|
| M1 | Connection (incl. FR-1.6 error distinction) + Keychain storage + album list + fetching one photo full-screen |
| M2 | Timed slideshow, preloading, shuffled order, multi-album merged slideshow, screensaver prevention |
| M3 | Settings page (incl. portrait display mode and image quality), date overlay |
| M4 | Stability testing (8-hour soak), memory tuning |

(Video playback is out of scope per Section 2.2.)

## 10. Decision Log

| Item | Decision | Date |
|---|---|---|
| Minimum tvOS | tvOS 26, also the development and test target (replaces the earlier 27.3 target) | 2026-12-24 |
| Deployment | Unrestricted: primarily self-install for personal use; no effort spent on App Store readiness | 2026-12-24 |
| Video playback | Not in this version (moved to future-maybe list) | 2026-12-24 |
| Authentication | API key only; no username/password login | 2026-12-24 |
| Portrait photo display | Both modes (centered black bars / side-by-side collage), user-configurable | 2026-12-24 |
| Network environment | Tailscale: Apple TV and server on the same tailnet; no app-layer HTTPS reverse proxy needed; self-signed cert support downgraded to Could | 2026-12-24 |
| Immich server version | v3.4.3 (confirmed); minimum v3.2.0. The endpoints used are also present in the v4.0.1 API spec | 2026-12-24 |
| Apple TV | Device runs tvOS 26 (confirmed); any Apple TV 4K generation supported | 2026-12-24 |
| Album photo retrieval | `POST /search/metadata`, because `GET /albums/{id}` no longer returns photos | 2026-12-24 |
| Multi-album slideshow | Moved from optional M5 into M2; the search endpoint accepts several albums in one request | 2026-12-24 |
| Collage mode | Never crops; black space allowed; an unpaired portrait is shown alone | 2026-12-24 |

## 11. References

- Official Immich API docs: https://api.immich.app (Authentication, Albums, Assets sections)
- Immich-Viewer (open-source tvOS precedent): https://github.com/adriankraemer/Immich-Viewer
- Immich Gallery (open-source tvOS precedent): https://github.com/mensadilabs/Immich-Gallery
- Immich official docs: https://immich.app/docs
- Tailscale Apple TV install guide: https://tailscale.com/docs/install/appletv
