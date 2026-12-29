# Game Nite

Real-world group games: Sardines, Curfew and Hot Zone. Native iPhone app + Supabase backend + a temporary web dashboard for organizers.

| Folder | What's in it |
|---|---|
| `ios/` | SwiftUI app (`GameNite.xcodeproj`), bundle ID `com.jordanfitts.GameNite`, iOS 18+ |
| `supabase/migrations/` | Database schema, row-level security and game functions (apply in order) |
| `supabase/tests/` | Database tests: whole games with fake users inside a rolled-back transaction, and a runner that needs no Supabase project |
| `web-legal/` | Privacy policy page (needs a public URL before public TestFlight) |
| `docs/` | Product requirements, TestFlight plan, the clickable HTML prototype |

## Setup
Supabase project: `bfilcrkwmkvrdnrbllbd` ("Game Nite IRL", Home OS organization, ca-central-1). It also holds an older, empty Home OS schema (people, chores, point_ledger, …); Game Nite's migration leaves those objects untouched.

1. Apply `supabase/migrations/*.sql` to the Supabase project.
2. Put the project URL and publishable key in `ios/GameNite/Data/Config.swift`.
3. Supabase dashboard → Authentication → Providers → **Apple**: enable, add `com.jordanfitts.GameNite` to Client IDs.
   (Email-code sign-in is built but switched off — `AppConfig.emailSignInEnabled` — until a custom SMTP sender exists.)
4. Mark organizers: `update profiles set is_organizer = true where id = '<user id>';`
5. Open `ios/GameNite.xcodeproj` in Xcode and run.

## The games
- **Sardines**: one or a few people hide, everyone else looks for them and piles in.
- **Curfew**: hunters tag runners inside a circle of light that shrinks. Runners caught become hunters; anyone still free at the end wins.
- **Hot Zone**: Blue and Gold take and hold zones for points. The team that's behind votes for a zone that scores triple.

Rules, numbers and the reasons for them: `docs/CURFEW_HOT_ZONE_SPEC.md`. `games.mode` says which game it is. For Curfew and Hot Zone the app asks `mode_state` for everything on screen and `mode_results` afterwards; the server moves the game along each time a phone asks, at most once a second. Sardines still uses its own functions.

## How the server stays in charge
Clients can read what row-level security allows but can't write game tables. Every change (join, ready, open lobby, start, pause, location reports, finds, remove, terminate) is a `security definer` database function that checks who's calling and the game's state, and writes an audit log entry for organizer actions.

Positions live in tables clients can't read at all. Players only get what `visible_positions()` and `my_clue()` compute for their role, and nothing while a game is paused or over. Roles are private (`game_roles`): you see your own; organizers see everyone's unless they're playing that game.

## Tests
- App: `xcodebuild test -project ios/GameNite.xcodeproj -scheme GameNite -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`
- Database: `node supabase/tests/local/run.mjs` builds an empty local database from the migrations and runs every test (setup is at the top of that file).
- App and server together: `ios/GameNiteTests/ServerRepliesTests.swift` reads real server replies saved in `ios/GameNiteTests/Fixtures`. After changing what the server sends, save them again with `node supabase/tests/local/run.mjs modes_full_game --fixtures ios/GameNiteTests/Fixtures`.
- Simulator UI without a server: launch with `-demoOrganizer` (Debug builds only). Add a demo from the lists at the top of `CurfewDemo.swift`, `HotZoneDemo.swift` and `OrganizerDemo.swift`.

## Stages
See `docs/TESTFLIGHT_PLAN.md`.
- Stage 1: sign-in, profiles, events, join by code/QR, live lobby.
- Organizer tools in the app (Organize tab), private roles.
- Stage 2: GPS sampling (foreground + background), live map by role, timeline, clues, finds, review queue, pause/emergency pause, results. Profile → GPS test.
- Stage 4 groundwork: in-app account deletion, reviewer sign-in, App Store Connect drafts (`docs/APP_STORE_CONNECT.md`).
- Push: admin broadcasts and in-game notifications.
- Incident reports: shield button on the game map → the organizer gets a push and a card with the player's live location; "Report the organizer" goes to Game Nite admins instead (hidden when the organizer is the only admin). Checks: `supabase/tests/incidents_test.sql`.
- Curfew and Hot Zone: migrations 15 to 18, their live screens and results, teams, zone editor and organizer maps. Apply the migrations before shipping an app build that offers them.
- Not yet: GPS-loss alerts, replay viewer.
