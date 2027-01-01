# HuntLocal — Treasure Hunt v0.2

A reusable community competition platform, starting in Bangor. The first live Supabase foundation and organiser event editor are implemented. A draft can be saved without GPS/challenge settings complete; it cannot launch a real competition.

## Run
Use a local static HTTP server at the repository root's public directory, e.g. `python -m http.server 8080 --directory public`. On Netlify, deploy the repository with the supplied netlify.toml. No build dependencies. `npm test` verifies recurrence, independent checkpoint copies, and validation.

## Supabase
The public client URL/key are in public/config.js (publishable key only, not a service role credential). The migration under supabase/migrations is recorded as applied to the treasurehunt project. Only an authenticated user with an explicit row in public.hunt_admins may read or change series/drafts. Anonymous access is revoked. A new account must first complete sign-up and any email confirmation; an authorised database operator then grants the account organiser membership after verifying the correct identity. Never enable self-assigned admin access. No live events, financial transactions, or player location collection are enabled.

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

Practice registration is not a live hunt; player GPS, secure device verification and server-controlled route/challenge gameplay still need implementation. Test work used rollback-only synthetic accounts, and no test identities or practice lobbies are retained. The security advisor's informational RLS notices about teams and members are intentional: those tables deny all direct access.
