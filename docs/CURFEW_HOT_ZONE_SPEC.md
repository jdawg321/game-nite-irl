# Curfew and Hot Zone: build contract

This is the first version of the rules. `RULES_2_SPEC.md` changes a lot of it and wins where they differ.

Repo: /Users/jordanfitts/Developer/game-nite-irl (SwiftUI iOS 18 app in ios/, Supabase SQL in supabase/). Only Sardines exists today.
We add two game modes. Everything below is binding. If something here is impossible, do the closest thing and say so in your report.

## Hard rules
- NEVER touch the live Supabase project: no Supabase MCP tools (any name), no SQL against it. Server work is tested only with the local harness.
- NEVER push, upload to TestFlight, deploy, publish, or change anything outside your own worktree and the scratch folder
  /private/tmp/claude-501/s/099303618411/scratchpad/build. Never work in the main checkout.
- Commit only on your own branch. End commit messages with: Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>
- Edit only files you own (see Ownership). Need a change elsewhere? Report it for the synthesizer.
- Stop only processes you started. Create your own simulator (`xcrun simctl create`) if you need one, and delete it afterwards.
- Sardines must behave exactly as before. Builds already on phones keep calling today's functions with today's arguments.
- Report honestly: what you ran, what passed, what you did not check.
- Copy: plain words, sentence case, short. No animal names, movie references, emoji in the app, or silly names. Feet/miles on screen (`Dist.text`), meters in code. "they" for any person.
- Reuse Theme, .gn/.display/.text fonts, Pill, Banner, SectionLabel, .panel(), .glowCard(), CTA/secondary styles, PhaseHeader, ShieldButton, MapTreatmentLayer.
  Blue = Theme.neon, Gold = Theme.warn, hint/caution = Theme.warn, outside the light = Theme.crit or a soft pink. Never color alone: add a word or icon.
- Accessibility: VoiceOver labels, Dynamic Type without clipping, Reduce Motion, 44 pt targets.
- The shield (incident) button and pause overlay stay on every live screen.

## Mockups (look at them before building UI)
PNG strips: /private/tmp/claude-501/s/099303618411/scratchpad/work/prev/v0.png (hunter A, hunter B, zones A, zones B, teams) and v1.png (picker, Curfew results A, B, Hot Zone results A, B).
HTML: /private/tmp/claude-501/s/099303618411/scratchpad/work/project/{G2-Moth (runner), G2-Dibs (in a zone), G2-Call (vote), C3-HuntA, C3-ZoneA, C3-Teams, C3-Pick, C3-ResCurA, C3-ResHzA, OB-HZ (walkthrough)}.dc.html
Chosen: hunter A (map first), zones A (drag on the map) PLUS a "Move here" button that puts the selected zone where the organizer stands, results A (headline). Do not build the B versions.

## Server: shared
- `games.mode text not null default 'sardines' check (mode in ('sardines','curfew','hot_zone'))`.
- player_role gains 'runner','hunter','blue','gold'. New enum values can't be used in the transaction that adds them, so they are their own migration.
- Roles/teams live in game_roles (self-readable; organizer-readable unless playing a started game).
- Migrations: 20261229000015_game_mode_roles.sql (enum values), 20261229000016_game_modes.sql (operator), 20261229000017_curfew.sql, 20261229000018_hot_zone.sql.
- `mode_elapsed(g public.games) returns double precision`: seconds since play began (hunters released / game live), measured BACK from ends_at so pauses never count:
  duration_s - extract(epoch from ends_at - coalesce(paused_at, now())). Negative before play begins. ALL mode timers are stored as elapsed seconds, never timestamps.
- Per-mode hooks. Operator creates working stubs; feature agents replace them with `create or replace` (same signatures):
  - `{m}_start(gid uuid, n int) returns void`: assign roles, create state. Called inside start_game after the shared checks, before the timeline is set. May raise a plain-English P0001 error.
  - `{m}_tick(gid uuid, el double precision) returns void`: called from tick_game under the game row lock while ACTIVE and before ends_at, at most about once a second (games.mode_ticked_at). May call finish_game.
  - `{m}_end_reason(gid uuid) returns text`: used by tick_game when time runs out (after a last {m}_tick at el = duration).
  - `{m}_state(gid uuid, uid uuid, playing boolean) returns jsonb`: mode fields only.
  - `{m}_results(gid uuid, uid uuid) returns jsonb`.
  m = curfew, hot_zone. None are executable by clients.
- `mode_state(gid uuid) returns jsonb` (client): member or organizer only; calls tick_game first; returns common fields merged with {m}_state:
  {"mode","phase":"countdown|head_start|live|paused|over","elapsed_s","duration_s","seek_starts_at","ends_at","organizer_view":bool}. While paused or over: common fields only, NO locations or people.
- `mode_results(gid uuid) returns jsonb` (client): only when FINISHED/TERMINATED, member or organizer. Common: {"mode","end_reason","duration_s"} merged with {m}_results.
- `create_game` gains `p_mode text default 'sardines'`; `default_config` stays for Sardines; mode defaults come from `mode_default_config(p_mode)`. `set_game_mode(gid, p_mode, p_config)` lets the organizer switch while DRAFT with nobody joined.
- `join_game(code text, app_modes text[] default null)`: for a non-sardines game not listed in app_modes raise 'Update Game Nite to play this one' (P0001). Old calls with only `code` keep working for Sardines. Hot Zone: joining (and re-joining) puts the player on the smaller team (random on a tie). Dropping the old signature means re-granting and avoiding an ambiguous overload.
- visible_positions returns no rows for new modes; people come from mode_state.
- Sardines-only functions (request_find, my_clue, my_ping, game_results, game_reveal) must do nothing harmful for new modes.
- Pushes: use claim_game_push + queue_push (sent once per seq). New preference kind 'moment' ("Game moments") added to set_notification_pref; mode pushes use kinds 'released','five_min','game_over','lobby','reminder' with wording for the mode, plus 'moment'. The two urgent ones, 'light_warning' and 'zone_vote', fall under the 'moment' preference in wants_push. Sardines wording unchanged. Emoji are OK in push titles only (existing style).
- security definer + `set search_path = ''`, `#variable_conflict` where needed, revoke from public/anon/authenticated then grant only client functions. RLS on, no policies, all privileges revoked for new tables. Foreign keys cascade on game delete AND on account delete (public.profiles(id)).
- Positions used for anything timed must be fresh; ignore fixes older than 60 s and accuracy worse than 35 m.

## Curfew rules
Config keys (defaults for 12 to 16 players): hunters 2 (1..8), method random|manual|volunteer, headStart true, headStartMin 2, durationMin 20, lightEndPct 59, hintEveryMin 2, lanternSpots 2, minPlayers 4, capacity 50, accuracyMax 20.
The game area (start point + boundary_m) IS the full light. Suggested by expected players: up to 17: 2 hunters, 220 m, 59%. 18 to 30: 4, 300 m, 53%. 31 to 42: 4, 340 m, 47%. 43+: 5, 380 m, 47%. Under 9: 1 hunter, 160 m, 60%. These are distances from the CENTER.
- Runners get the head start; hunters wait. Then `durationMin` of play.
- Light: full for the first 25% of play, shrinks and drifts for 60%, still for the last 15%. Center and radius move linearly to the end circle. End radius = max(40 m, boundary*lightEndPct/100). Drift distance = min(49 m, start radius - end radius) in a random direction, so the light never leaves the circle the organizer walked.
- Hint every hintEveryMin of play: one random runner who isn't unseen. Hunters get a circle of radius 45 m that contains the spot but is not centered on it. Never says who. Shown for 60 s.
- Lanterns at 20%, 40%, 60% of play: random spot within 70% of the current light's radius. A runner within 15 m for 10 s takes one of lanternSpots and is unseen (no hints about them) for 20% of play. It goes out when spots run out or after 15% of play. Hunters see it too.
- Outside the light (distance > radius + min(accuracy,15)) for 60 s in total since they left: hunters see that runner live until they are back in. The runner is warned at once (push light_warning at most once per 2 min, screen warning, haptic).
- A runner's phone silent for 90 s: hunters see the last known spot, marked old. If it never sent a location there is no spot, so after 90 s of play hunters get the runner's name instead.
- Tag = light touch. Runner calls `curfew_tagged(gid uuid, by_user uuid default null)`; they become a hunter at once; by_user must be a current hunter, gets +1 tag. `curfew_undo_tag(gid uuid, uid uuid)`: organizer only, live game, puts a mistaken tag back.
- Ends when no runners are left ('Every runner was caught') or time runs out ('1 runner made it' / 'N runners made it'). Everyone free at the end shares 1st; the rest rank by how long they lasted; starting hunters are listed by tags.
curfew_state fields:
{"me":{"role":"runner|hunter","started_as","tags","tagged_at_s","unseen_until_s","outside":bool,"outside_s","exposed":bool,"lantern_progress_s"} (null for a watching organizer),
 "light":{"start":{"lat","lng","radius_m"},"end":{...},"hold_s","shrink_s"},
 "lantern":{"n","lat","lng","radius_m","dwell_s","spots_left","lit_at_s","ends_at_s"}|null,"next_lantern_s":number|null,
 "counts":{"runners","hunters"},
 "hint":{"lat","lng","radius_m","at_s"}|null (hunters and watching organizer only),"next_hint_s",
 "taggers":[{"user_id","name"}] (runners only: current hunters, for "Who tagged you?"),
 "people":[{"user_id","name","lat","lng","group":"me|hunter|runner","stale":bool,"outside":bool,"recorded_at"}],
 "no_location":[{"user_id","name"}] (from 90 s of play: hunters get runners whose phone never sent a location, a watching organizer gets anyone)}
people: hunters get fellow hunters + exposed or silent runners; runners get only themselves; a watching organizer gets everyone. Before play begins hunters learn nothing about runners.
curfew_results: {"me":{...same ids},"survivors":[{"user_id","name"}],"runners":[{"user_id","name","place","lasted_s","survived","shared"}],"hunters":[{"user_id","name","tags","started":bool}],"most_tags":{"name","tags"}|null}

## Hot Zone rules
Config keys (defaults): headStart false, headStartMin 3, durationMin 20, zones 5 (3..7), zoneRadiusM 20, takeS 20, multiplier 3, minPlayers 4, capacity 50, accuracyMax 20.
Suggested by expected players: up to 17: 3 zones, 15 min, radius 20 m, area 230 m. 18 to 31: 5, 20 min, 20 m, 230 m. 32+: 7, 20 min, 25 m, 280 m.
- `set_zones(gid uuid, p_zones jsonb)` organizer, before start: [{"name","lat","lng"}], 3 to 7, names 1 to 16 characters and unique, each wholly inside the area, centers at least 2.5 radii apart. Plain-English errors. Changing the start point or the radius later must not leave invalid zones: start refuses with a clear message.
- `game_zones(gid uuid) returns jsonb` (client; organizer, or a member): [{"id","name","lat","lng","radius_m"}].
- `shuffle_teams(gid uuid)` organizer, lobby/draft: even random teams. Organizer moves one player with set_player_role(gid, uid, 'blue'|'gold'). `my_team` comes from game_roles. Start: anyone without a team goes to the smaller one; refuse if a team is empty.
- A team with more fresh players inside a zone for takeS in a row takes it. A tie or losing the lead resets the timer. A phone quiet for 60 s doesn't count.
- Every zone held scores 1 point per 5 s of play, times multiplier while hot. Score by whole 5 s slots since the last tick so late ticks lose nothing.
- Vote at 50%, 70%, 85% of play: the team behind (random on a tie) votes for 20 s, `hot_zone_vote(gid uuid, zone_id int)`, changeable. Most votes wins, ties random, no votes: random zone. Hot for 15% of play. Late ticks must still open, close and expire in the right order.
- Nobody sees opponents' locations. Teammates see each other.
- Ends on time only: 'Blue wins 702 to 655' / 'Tied at 700'.
hot_zone_state fields:
{"me":{"team":"blue|gold","zone_id":int|null,"zones_taken","zone_time_s"} (null for a watching organizer),
 "score":{"blue","gold"},"teams":{"blue":n,"gold":n},
 "zones":[{"id","name","lat","lng","radius_m","owner":"blue|gold"|null,"taking":"blue|gold"|null,"taking_s","contested":bool,"hot":bool,"blue":n|null,"gold":n|null}] (counts only for the zone you stand in, or a watching organizer),
 "hot":{"zone_id","called_by","until_s"}|null,"next_vote_s":number|null,
 "vote":{"round","team","closes_at_s","my_vote","tally":[{"zone_id","votes"}]}|null (tally and my_vote only for the voting team; the other team just gets round, team, closes_at_s),
 "people":[{"user_id","name","lat","lng","group":"me|blue|gold","stale","recorded_at"}]}
hot_zone_results: {"winner":"blue|gold|tie","score":{...},"me":{"team","zones_taken","zone_time_s"}|null,"players":[{"user_id","name","team","zones_taken","zone_time_s","place"}],"hot_zones":[{"zone","called_by","at_s"}]}
"zones_taken" counts takeovers you were standing in when the zone flipped.

## App: shared (operator)
- `GameMode` enum (sardines, curfew, hot_zone; unknown value decodes to `.unknown` and shows "Update to play this one"), `Game.mode` (missing key = sardines). PlayerRole gets the new cases and must not fail on unknown values. GameConfig keeps every key above with safe defaults and only sends keys that belong to the mode.
- `ModeStore` (@MainActor @Observable, on AppState as `mode`): polls mode_state every 3 s while a curfew/hot_zone game is live, keeps `receivedAt`, exposes `elapsed(at: Date)` (advances locally, frozen when paused), typed `curfew: CurfewState?`, `hotZone: HotZoneState?`, results, offline flag, and a `call(_:params:)` helper then refresh. LiveGameStore keeps GPS reporting and does no Sardines polling for these modes. Location is sent every 5 s in these modes (25 s in Sardines).
- LiveGameView, results and walkthrough switch on mode: `CurfewGameView(game:)`, `CurfewResultsView(game:)`, `CurfewWalkthroughScene`, `HotZoneGameView(game:)`, `HotZoneResultsView(game:)`, `HotZoneWalkthroughScene`, all stubbed by the operator, so everyone compiles from the first minute. Walkthrough memory is already keyed by game name.
- Demo hook: `CurfewDemo.load(app:args:)`, `HotZoneDemo.load(app:args:)`, `OrganizerDemo.load(app:args:)` called from loadDemo; sample data, no network. Args start with -demoCurfew…, -demoHotZone…, -demoModes…
- join sends app_modes ["sardines","curfew","hot_zone"].

## Ownership
- operator: migrations 15 and 16, supabase/tests/modes_test.sql, supabase/tests/local/ (harness), all existing Swift files' wiring, new Data/GameMode.swift and Data/ModeStore.swift, stubs, docs/CURFEW_HOT_ZONE_SPEC.md (this file).
- curfew-server: 20261229000017_curfew.sql, supabase/tests/curfew_test.sql.
- hotzone-server: 20261229000018_hot_zone.sql, supabase/tests/hot_zone_test.sql.
- curfew-app: ios/GameNite/Curfew/** and ios/GameNiteTests/CurfewTests.swift (models CurfewState/CurfewResults, light math, live view for runner and hunter, tag flow, results, walkthrough beats + scene, demo).
- hotzone-app: ios/GameNite/HotZone/** and ios/GameNiteTests/HotZoneTests.swift (models, live view, vote, results, walkthrough beats + scene, demo).
- organizer-app: ios/GameNite/Views/OrganizeView.swift, StartPinPicker.swift, EventsView.swift, EventDetailView.swift, NotificationsView.swift, Data/OrganizerStore.swift, new ios/GameNite/Organize/** and ios/GameNiteTests/OrganizerModesTests.swift (picker with only the three playable games, expected-player setup, per-mode rules editor, zone map, teams with switch and shuffle, organizer live map from mode_state, undo tag, mode name on events and lobbies, "Game moments" switch). Lobby team badge: Views/GameView.swift.

## Tools
- Build/test: in <worktree>/ios: `xcodebuild test -project GameNite.xcodeproj -scheme GameNite -destination 'id=<your simulator>' -derivedDataPath build -clonedSourcePackagesDirPath <own dir>`. Copy /Users/jordanfitts/Developer/game-nite-irl/ios/build/SourcePackages to start faster. The Xcode project uses file-system-synchronized groups: new files are picked up by themselves.
- Screenshots: `xcrun simctl launch <id> com.jordanfitts.GameNite -demoOrganizer <args>` then `xcrun simctl io <id> screenshot`. Look at every one you take.
