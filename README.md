# HuntLocal — Treasure Hunt v0.7

A reusable community competition platform, starting in Bangor. The first live Supabase foundation and organiser event editor are implemented. A draft can be saved without GPS/challenge settings complete; it cannot launch a real competition.

## Run
Use a local static HTTP server at the repository root's public directory, e.g. `python -m http.server 8080 --directory public`. On Netlify, deploy the repository with the supplied netlify.toml. No build dependencies. `npm test` verifies recurrence, independent checkpoint copies, and validation.

## Supabase
The public client URL/key are in public/config.js (publishable key only, not a service role credential). The migration under supabase/migrations is recorded as applied to the treasurehunt project. Only an authenticated user with an explicit row in public.hunt_admins may read or change series/drafts. Anonymous access is revoked. A new account must first complete sign-up and any email confirmation; an authorised database operator then grants the account organiser membership after verifying the correct identity. Never enable self-assigned admin access. No cash competitions or financial transactions are enabled. Free practice gameplay is described below.

The event editor stores event-specific, private JSON plans with GPS coordinate pairs, an arrival radius, preferred team capacity, destination clue, and multiple challenge definitions (text, observation, photo or QR). Each generated event date is an independent draft row; copying a plan requires an explicit action and new checkpoint/challenge identities. Optimistic revision checks prevent silent overwrite from another device.

Schema verification used rollback-only synthetic identities: admin created three independent monthly drafts; editing one incremented its revision without altering the others; a non-admin could not see drafts or create a series. Supabase security advisor returned no lints at the time of the migration.

## Roadmap
- Run organiser account login and full end-to-end save after assigning the initial admin.
- Lock per-event routes and challenge variants as a server-controlled competition snapshot.
- Team membership and device-specific check-ins; authoritative server routing and game state; safe and balanced pedestrian routes; server-controlled challenge reveals and answers; anomaly flags and manual review.
- Consent, safety, accessibility, location privacy, permissions, retention and event/competition rules. No prizes processed until reviewed.
- The player walkthrough is a browser-only legacy simulation with sample locations and clues, not connected to live event drafts.

## v0.3 — practice registration
The separate player registration page is public, but free test lobbies must be opened explicitly by an authorised organiser. It copies only safe event metadata and preserves team limits when registration is reopened. Each confirmed-email account can join only one team per event; the server serializes registration updates, enforces event and team limits, protects random captain-only invite codes, and requires the minimum player count before a captain may lock the roster. Team and member tables deny direct API access; checked invoker RPCs call internal privileged functions. Existing event drafts and prize details stay private.

Practice registration is available independently of the server-controlled practice game described below. Test work used rollback-only synthetic accounts, and no test identities or practice lobbies are retained. The security advisor's informational RLS notices about teams and members are intentional: those tables deny all direct access.


## v0.4 — free live practice
- Organiser saves a route with GPS coordinates, radii, preferred capacities, and text/observation challenges. Open registration, have every player register on their own confirmed-email account, then lock each roster. Start explicitly. Locked teams enter the game; registration closes and the saved route is snapshotted.
- Initial team assignment is round robin; later checkpoints prioritise the lowest active-team / preferred-capacity ratio among unvisited locations, breaking ties by distance then order. Capacity is soft: assignments count travelling teams, not measured crowd occupancy.
- Each team only receives its current clue. Check-ins require a precise GPS fix no more than 60 seconds old, with the full reported uncertainty circle inside the checkpoint. The server records attendance time, distance, accuracy and a browser UUID, not the submitted latitude/longitude. All players must check in within a rolling two-minute window to view and answer a challenge.
- The server compares text answers case-insensitively and normalises whitespace; incorrect answers incur a five-second cooldown. Current visit and challenge index prevent duplicate submissions. Each location is visited once. The team can finish after every checkpoint.
- The organiser may pause or resume; challenge prompts are hidden and progression is blocked while paused. Resumption requires fresh check-ins. The organiser sees counts of assigned/finished teams and unusual travel-speed flags.
- Browser identifiers and client-provided GPS **are not proof against sophisticated spoofing**. No cash events, payout automation, QR/photo challenge verification, official timed leaderboard, anti-tamper/device attestation or formal prize review are enabled. Physically survey each practice route, use safe walking locations, explain location data, and test with two phones before running larger events.
- Rollback-only integration tests in `tests/practice_game.sql` simulate 100 teams, balanced initial allocation, access control, attendance gates, invalid readings, device reuse, pause, route completion, and private clues. Only run them in a test database or with their explicit rollback intact.

### v0.4.1 — easier checkpoint setup
Organisers can capture the current GPS position while physically standing at a safe public checkpoint; manual coordinate entry remains available.

## v0.5 — checkpoint map and address lookup
In the organiser editor choose **Search / choose on map**. The map starts on a saved checkpoint (Bangor city centre for a new Bangor event; UK overview otherwise), and loads only when opened. Tap or drag the pin, enter coordinates manually, or request a precise phone GPS reading. The circle shows the configured radius (10–200 metres). Apply changes and separately save the event draft. Existing address notes are preserved. Location selection is available even in local demo mode; address search requires a real organiser account.

### Enable address lookup
Register a free project at https://myprojects.geoapify.com/, then place the new API key in the Netlify project's **Environment variables** as `GEOAPIFY_API_KEY`, scope **Functions**, production context. Mark it as a secret. Deploy again for the new environment variable to take effect. Do not add the key to GitHub, public/config.js, or the browser. The `/api/checkpoint-search` POST function verifies the caller against Supabase's existing admin-only RLS membership, accepts explicitly submitted public landmark searches, rate-limits requests by IP/domain, and sends only the search string and a coarse town bias to Geoapify. No phone coordinates are sent to the geocoder. Geoapify results are suggestions: organisers must verify the precise point. This code does not enable paid API usage or cash events.

The map uses Leaflet 1.9.4 with integrity-pinned CDN assets and OpenStreetMap's standard raster tiles for low-volume, interactive organiser use only, with visible attribution, browser caching and normal referrers. Follow https://operations.osmfoundation.org/policies/tiles/; no bulk downloads or player-side maps. Switch to a dedicated provider with a suitable commercial plan if usage grows. If tiles or geocoding fail, coordinates and device GPS remain available. Tests use mocked upstream responses and never spend real geocoding credits.

### Deployment verification
The production build runs the local unit tests and performs one forward-geocoding smoke check against the public Bangor Castle landmark when a Geoapify key has Builds scope. The generated `/geocoding-status.json` reports the provider's build-time status and timestamp only. It never publishes the key, raw provider output or a player's location. The check does not gate the map or prevent a deploy during a provider outage. A valid result verifies the credential and provider connection at build time; the organiser-authenticated runtime search remains independently protected.


## v0.6–0.7 — practice leaderboard and organiser control room
- Event participants can request a live, participant-only leaderboard showing the top 50 and their own team; team names, progress and server finish time are visible, but other teams' current checkpoints, clues, accepted answers, coordinates, flags and member data are not. Rankings use absolute server finish timestamps; identical timestamps share a place. Elapsed time is wall-clock time including pauses.
- From a started event choose **Open control room**. The organiser sees assigned load versus preferred capacity, fresh check-in counts, team progress, finish order, wrong attempts and flagged teams. Assigned load is not a live count of people physically present. Refreshes every ten seconds while the control room is visible and a team evidence panel is not open.
- View a team's latest accepted GPS readings (distance and accuracy, time and travel flag); review flags manually. Ending is permanent; unfinished teams become incomplete and cannot continue. Only after ending may an organiser record cleared, excluded or needs-review decisions with an append-only reason/time audit. Flagged or manually pending finishers must be resolved before practice results can be published; publication freezes decisions. No money or prize payouts.
- Browser GPS and browser IDs remain spoofable. Flags alone are not disqualification evidence; the logged reading is the latest accepted sample and flag persists. Inspect physical conditions and review with a human organiser. Tests in `tests/competition_control.sql` use synthetic, rollback-only data and verify the entire game plus access, ranks/ties, close, review and final publication.
- The local editor also offers a clearly marked fictional control room preview; it never changes an actual event.


### v0.8 — Player installation and live safety state

Player HQ is a progressive web app with its own home-screen icon, Android install prompt where supported, and manual Android/iOS instructions. There is no requirement to publish an app-store binary for the free pilot. Sessions continue to be in-memory; users must sign in again after a fresh page load.

The worker caches only a generic offline fallback. It deliberately does not store game data, credentials, clues, answers, or GPS, and never queues actions. A successful read of the current team/game state is required within 15 seconds to show a current clue or start a GPS/check-answer action. On lost connection, foreground return or expired freshness, the player hides stale clues and requests a server refresh. The server remains authoritative at submission time. Players must stop if unable to confirm live safety state. Assigned load and accepted readings are not live crowd counts or tamper-proof location proof.

The physical pilot still needs two phones with real location permission, network loss/reconnect testing, and observation of actual check-in accuracy. QR/photo evidence and cash payouts remain disabled pending safe design/validation; don't attach markers to property without permission.

### v0.9 — Event-specific QR checkpoint markers

Choose QR checkpoint marker as an arrival challenge. The editor generates a cryptographic code with 96 random bits; save the draft, then print an individual marker or the whole sheet. Copying a plan rotates all QR codes. The server validates canonical codes and registers code hashes with a unique constraint at event start, rejecting duplicate or previously started-event codes. Codes remain private in admin-only drafts and frozen snapshots, and never appear in the player's clue/status, standings, or evidence output. Reprinting from an edited draft is blocked after start if the frozen revision differs.

Once all roster members have fresh, accurate GPS check-ins, one teammate may scan the marker using browser-native QR support where available, or manually type the printed code. Camera frames remain local; no photos are uploaded. An accepted code is recorded with challenge number, player nickname (on organiser retrieval), and server time, not the code itself. The normal answer cooldown, current visit and pause/closed guards apply. Native scan support varies across devices; the manual fallback is required. A physical printed marker can be shared/photographed, so this is an additional challenge rather than tamper-proof presence or camera attestation. Photo challenges remain disabled. No cash prizes.

QR encoding is local, using the MIT-licensed Arase encoder bundled from qrcode-terminal 0.12.0 (see public/vendor/qr-license.txt). Tests verify generated QR matrix structure, code normalization, copy rotation, and readiness. The deployment's database test is in tests/qr_markers.sql and rolls back all synthetic fixtures. Independent local libzbar decoding was also checked.

### v0.10 — Practice rules and safety preflight

The organiser can add public event-specific briefing text alongside the standard free-practice rules. Additional instructions are saved on the event draft; registration snapshots the full rules and a SHA-256 version. The instructions cannot be edited once a lobby exists. Each confirmed player must acknowledge the exact version before creating/joining a team; the captain cannot do so for other players. Organiser registration and evidence views show the acknowledgement count or time. No direct access to the private acknowledgement table is granted. Existing pre-migration lobbies remain legacy-compatible (there were no existing lobbies at rollout).

Starting a new practice event requires the organiser to confirm route access/safety, permission and placement for any QR markers, and player safety briefing. The private preflight record includes the exact saved draft revision, organiser identity and server time. A later saved draft edit invalidates the confirmation and requires a fresh preflight; it does not change the already-registered rules. This is an organiser attestation, not a physical inspection or legal approval by the app. Practice results and cash prize processing remain separate; no entry fees or payouts.

Rollback-only database test: tests/practice_rules.sql.

Starting allocation now respects each checkpoint's preferred capacity. The server ranks slots by (next assigned number / capacity), using saved checkpoint order for ties. Equal capacity still gives round-robin-equivalent counts (100 teams and 10 points at 10 teams each). Unequal capacity is proportionally distributed; if team count exceeds the combined preference, oversubscription is proportional and the organiser sees a draft warning. Subsequent assignments use the projected load including the new team, then straight-line distance and checkpoint order as tie-breaks. This is assigned-team scheduling, not pedestrian routing, safe crowd certification, or real-time occupancy. Forecasts of full registration or locked teams mirror the initial assignment algorithm.

Rollback-only database test: tests/capacity_allocation.sql.

### v0.11 — Private practice photo evidence and results export

Organisers can select **Photographic evidence** on any checkpoint. Specify a safe object/landmark and what must be visible. All roster members must have fresh GPS check-ins before a teammate can prepare or submit the image. The phone's camera/file picker is requested, and the browser re-encodes the selected image into a bounded JPEG (maximum 256 KiB), removing original file metadata in normal browser operation. Preview locally, then explicitly submit. A previous upload can be retried if a check-in expires or the connection is interrupted. Photo selection is not proof of live camera capture.

Private Supabase Storage bucket `huntlocal-practice-photos` accepts only reserved JPEG uploads; client roles cannot read other participants' files, overwrite uploaded images, or delete files. Only organisers may view images through authenticated access. Server-side reservation and finalization check the current visit, every member's fresh check-in, pause/end status, the object owner and bounded file metadata. No public image links or exact coordinates are written to results. The event budget is 1,000 potential submissions across locked teams (maximum 250 MiB in file data); the editor forecasts full-registration volume.

After the hunt closes, organisers view evidence per team and record an approve/reject/needs-review decision and reason for each submitted photo. Matching stored ETags are a review hint only; they are not proof of fraud or image similarity. A finished team with unresolved or rejected photos cannot be included in final results until evidence is approved, or the result is explicitly excluded. Review decisions lock at publication. Export published standings as CSV, including event, area, rank, team, completion/time and decision; potentially formula-like text is escaped. Once published, an organiser can explicitly remove this event's stored files when no longer needed, retaining review history and the locked result. No automatic retention schedule is enabled; agree a retention policy before public use.

Database regression tests (including `tests/photo_evidence.sql`) use rollback-only synthetic records and verify access, GPS gate, missing-object rejection and review locks. Actual browser capture, authenticated Storage transfer, download and deletion still need the two-phone field pilot; a file picker, browser GPS and photo alone are not tamper-proof. Cash prizes and paid entry remain disabled. Avoid photographing people, number plates and private information; do not use unsafe or inaccessible subjects.

### v0.12 — Optional scheduled starts and private event announcements

Choose **Event timing → Registration deadline** for each event draft. Manual practice is the default and preserves the old workflow. A scheduled event freezes the UK start and cutoff the first time registration opens. The server converts UK local time to an unambiguous timestamp (rejecting ambiguous or nonexistent UK daylight-saving transition times). After the cutoff, creating, joining, leaving and locking teams or acknowledging registration rules is blocked even if a player has an old screen. The public registration feed uses the effective server state; no cron job is needed. No early start is permitted, and the organiser must still confirm the safety preflight and explicitly start the event. Reopening registration after the deadline is blocked. There is no automatic cancellation or start.

The registration panel and control room allow an organiser to post plain-text private announcements of up to 500 characters to the registered members of that event. Only that event's members can read them through their team feed or acknowledge them. A safety alert on an active game pauses gameplay and saves the alert in one transaction; resume remains a separate manual decision and requires fresh GPS check-ins. Announcements are capped at 100 per event; individual acknowledgements are idempotent, and the organiser can review aggregate receipt counts. Messages are locked once results are published. No SMS, email, background push or delivery guarantee is enabled. Offline/background phones may not receive a message: use physical event briefing and a separate contact plan. Acknowledgement is not proof of compliance.

Rollback-only integration test: `tests/scheduled_practice.sql` verifies schedule freezing, server-side deadline and early-start blocking, member-only message access, acknowledgement counts, safety pause and manual resume. The real two-phone trial remains necessary, and cash prizes/entry fees remain disabled.
