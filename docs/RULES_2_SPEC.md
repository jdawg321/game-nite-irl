# Manhunt Curfew and moving Hot Zone: build contract (rules version 2)

Repo: /Users/jordanfitts/Developer/game-nite-irl. main is at build 8: Sardines, Curfew and Hot Zone (rules version 1) are built and LIVE.
docs/CURFEW_HOT_ZONE_SPEC.md is the version 1 contract. Everything in it still holds unless this file changes it, including its hard rules, copy style, accessibility, privacy and "Tools" sections. This file wins where they differ. If something here is impossible or unsafe, do the closest thing and say so in your report.

## Hard rules
- NEVER touch the live Supabase project: no Supabase MCP tools of any name, no network calls to it. Server work runs only on the local harness.
- NEVER push, upload, deploy, publish or bump the build number. Never work in the main checkout. Only your own worktree and /private/tmp/claude-501/s/099303618411/scratchpad/build.
- Migrations 1 to 18 are applied live: NEVER edit them. Add new ones only. They must run on a database that already has data, in order, once.
- Commit on your own branch, ending messages with: Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>
- Edit only files you own. Need a change elsewhere? Report it for the synthesizer.
- Stop only processes you started. Create your own simulator with `xcrun simctl create` and delete it after. Never touch existing simulators.
- Sardines behaves exactly as before, on build 7, 8 and 9.
- Copy: plain words, short, sentence case. No animal names, movie references, silly names, or emoji in the app (push titles may have one). Feet and miles on screen. "they" for any person.
- Report honestly what you ran, what passed and what you did not check.

## Mockups (look before building UI)
PNG strips in /private/tmp/claude-501/s/099303618411/scratchpad/work/prev: s0.png (tap battle A, duel B, two zones live, call the next zone), s1.png (new zone opened, pick a game, Hot Zone rules), r0.png (old vote list, old vote map, jailbreak all, jailbreak one at a time, Curfew rules), r1.png (hunter with no hints, in jail, two older one-zone screens).
HTML in .../work/project: R6-Tap, R6-Map, R6-Call, R6-New, R6-Pick, R6-Rules, R5-JailB, R5-Jailed, R5-Hunt, R5-Rules (.dc.html).
CHOSEN: R6-Tap, R6-Map, R6-Call, R6-New, R6-Pick, R6-Rules, R5-JailB (one at a time), R5-Jailed, R5-Hunt, R5-Rules. DO NOT build: R6-Duel, R5-JailA, R5-CallA, R5-CallB, R5-Zone, R5-Moved.
Existing screens stay the base: extend them, keep the shield button, pause overlay, offline banner and everything else a player relies on.

## Old app versions
- New app sends app_modes ["sardines","curfew","hot_zone","curfew2","hot_zone2"]. join_game lets someone into a curfew game only with "curfew2" and a hot_zone game only with "hot_zone2"; otherwise 'Update Game Nite to play this one'. Sardines unchanged.
- Config gets `rules: 2` for curfew and hot_zone (always 2 after mode_config). create_game and set_game_mode refuse those modes with 'Update Game Nite to set up this one' when p_config lacks "rules": 2, because build 8 can't show these games. update_game_config keeps rules at 2.
- Migration: raise and stop if a curfew or hot_zone game is PREPARING, ACTIVE or PAUSED. Existing DRAFT/LOBBY ones get their config normalized; people already in them keep their place but are marked `game_players.needs_update`, and start_game refuses, by name, until they've updated and joined again. Results of version 1 games already FINISHED must still open, on build 8 too: keep every key mode_results returned, only add.

## Server files
- 20261230000019_jailed_role.sql: enum value 'jailed' on player_role, alone.
- 20261230000020_rules2.sql: shared: mode_default_config, mode_config, join_game, create_game, set_game_mode, push wording, the live-game guard. (operator)
- 20261230000021_curfew_manhunt.sql (curfew-server), 20261230000022_hot_zone_moving.sql (hotzone-server).
- Same privilege rules as version 1: security definer, empty search_path, revoke from public/anon/authenticated, grant only client functions to authenticated; RLS on and all table privileges revoked on new tables; cascade on game and account delete.
- All timers are seconds of play (mode_elapsed). Late or skipped ticks, pauses mid-timer and two calls at once must give the right result.
- set_player_role must never set 'jailed' by hand.

## Curfew
Config (defaults): rules 2, hunters 2 (1..8), method random|manual|volunteer, headStart true, headStartMin 2, durationMin 20, onTag "join"|"jail" (join), lightShrinks true, lightEndPct 59, hints false, hintEveryMin 2, lanterns false, lanternSpots 2, minPlayers 4, capacity 50, accuracyMax 20. lanterns true forces hints true, on the server and in the editor.
- lightShrinks false: the light is the whole game area for the whole game. No "shrinking" push. The outside rule still applies to the game area's edge.
- hints false: no hints, no hint pushes, hint and next_hint_s null. lanterns false: no lanterns, lantern and next_lantern_s null.
- onTag "join": exactly as today.
- onTag "jail": two fixed sides. A tagged runner gets role 'jailed' at once and walks to the jail. by_user gets the tag. Hunters never change. Jailed players are out of hints, lanterns, outside-the-light and silent-phone rules, and see only themselves.
- The jail is a 15 m circle. It is at the start point unless the organizer moves it before the start with set_jail(gid, p_lat, p_lng) (null, null puts it back). It must stay inside the light for the whole game with 20 m to spare: set_jail refuses in plain English when it can't be, curfew_start picks the light's drift so it holds (less drift, or none, if needed) and rechecks because the area can change later. game_jail(gid) returns {"lat","lng","radius_m","moved"} to the organizer or a member; null when onTag is join.
- Rescue: a free runner who stays in the jail circle for 10 s (measured between fresh locations, like the lantern) frees ONE person who has arrived (fresh location within 20 m of the jail). Who: the one they picked with curfew_pick_rescue(gid, uid), else whoever has been in jail longest. To free another they must leave the circle and come back. Two rescuers at once free two different people. If nobody has arrived, the rescuer's time keeps and the first arrival is freed.
- The freed player is a runner again and can't be tagged for 20 s of play: curfew_tagged says 'You can''t be tagged for N more seconds' and changes nothing.
- A hunter within 15 m of the jail for 20 s gets me.too_close true (screen message only: "Step back from the jail unless you're chasing someone").
- Pushes (kind moment): jailed player "You're free" with who freed them; hunters "Someone broke out of jail"; everyone in jail and free runners need no push when someone is jailed.
- Ends when no free runner is left ('Every runner was caught') or on time ('N runners made it' counts free runners only). Undo tag works from jail too.
- Results: lasted_s is total time free (time in jail doesn't count). survived = free at the end. Ranking as before on those.
curfew_state adds:
 "rules":{"on_tag","light_shrinks","hints","lanterns"},
 "me": + "jailed_at_s", "at_jail":bool, "safe_until_s", "too_close":bool, "rescues", "rescue":{"target":uuid|null,"progress_s","need_s":10,"must_leave":bool}|null (only while in the circle); role may be "jailed",
 "jail":{"lat","lng","radius_m":15,"people":[{"user_id","name","since_s","arrived":bool}]}|null (people [] for hunters; jailed players and free runners get the list),
 "undo":[uuid] (only for an organizer who plays as a hunter in a jail game: whose tag they can take back, for Organize > Players),
 "counts": + "jailed".
 A watching organizer sees everyone; group may be "jailed".
curfew_results adds: "on_tag", me + "rescues","times_jailed"; runners[] + "rescues"; "most_rescues":{"name","rescues"}|null.

## Hot Zone
Config (defaults): rules 2, headStart false, headStartMin 3, durationMin 20, zones 6 (5..10: spots on the map), zonesLive 2 (2..3), zoneOpenMin 4 (2..10), zoneRadiusM 20, takeS 10, minPlayers 4, capacity 50, accuracyMax 20. multiplier is gone. set_zones takes 5 to 10 spots and start refuses fewer than 5; other placement rules unchanged. ids 1..10.
Words: a "spot" is a place the organizer put on the map. A "zone" is a spot that is live now.
- At the start zonesLive random spots open. L = zoneOpenMin in seconds, k = zonesLive. Lane i (0..k-1) first closes at L*(i+1)/k, then every L. When a zone closes, the next one in that lane opens at the same moment, unowned, and stays put for its L. A close that would land in the last 60 s of the game doesn't happen: that zone stays open to the end.
- 30 s before each close, the team behind at that moment (random on a tie) votes on where the next one opens: hot_zone_vote(gid, zone_id), changeable. Candidates: every spot not live. Most votes wins, ties random, no votes random. The other team learns where only when it opens.
- Points: every live zone a team holds scores 1 per 5 s. No multiplier.
- One team alone inside for takeS in a row takes the zone (also from the other team). More people doesn't matter any more when both teams are inside.
- BOTH teams inside = a tap battle. The bar ("meter") runs from -100 (Gold) to 100 (Blue), starting at 0. Taps move it 1 each toward your team. When it reaches a team's end that team takes the zone (or keeps it). It stays there and can be pushed back. The holder keeps scoring until it's taken. Count at most 6 taps a second per person, and never let the bar move more than 10 a second in total, so a full swing from the middle takes at least 10 s. When only one team is left the bar is kept for 10 s in case someone's GPS jumped, then it resets and the stay-alone rule runs. During those 10 s the players still inside keep getting "battle" in hot_zone_state, with 0 for the other team's count, so the app can say the other team stepped out; everyone else gets null.
- hot_zone_tap(gid uuid, zone_id int, n int) returns jsonb {"meter","counted","battle":bool,"owner"}: the app sends its taps every 1.5 to 2 s in a batch. Counts only for a player with a fresh location inside that live zone while both teams are inside; otherwise counted 0, never an error for ordinary races (zone just closed, stepped out, paused, game just ended). Cap by the play time since that player's last batch (at most 4 s of credit), so retries and huge numbers gain nothing. It must be cheap: up to 25 people in one battle, so think about locks and don't run a full tick for each batch if you can avoid it. No deadlocks with tick_game.
- A quiet phone (60 s) isn't inside. Nobody ever sees opponents' locations.
- Pushes: 'zone_vote' to the voting team when a vote opens; 'moment' to everyone when a new zone opens ("New zone: Bridge", and who called it); 'moment' to the players inside when a battle starts, at most once a minute per zone ("Both teams are at Oak", "Open Game Nite and tap").
hot_zone_state:
{"me":{"team","zone_id","zones_taken","zone_time_s","taps"}|null,
 "score","teams","people" as before,
 "zones":[live ones only: {"id","name","lat","lng","radius_m","owner","taking","taking_s","opened_s","closes_s","battle":{"meter"}|null,"blue","gold"}] (blue/gold counts only for the zone you stand in, or a watching organizer),
 "spots":[{"id","name","lat","lng"}] (not live now),
 "vote":{"round","team","closing_zone_id","closes_at_s"} + for the voting team and a watching organizer {"tally":[{"zone_id","votes"}],"voted","voters"} + "my_vote" for a voter, or null,
 "next_vote_s":number|null,
 "last_opened":{"zone_id","called_by":team|null,"opened_s","closed_zone_id"}|null (null for the zones that opened at the start),
 "take_s":number}
Results: as before, me and players[] + "taps"; "hot_zones" keeps its shape and lists the zones a team called, in order.

## App, shared (operator)
- GameConfig: new keys above, rules always sent as 2 for the two modes, multiplier removed, lanterns forces hints. PlayerRole.jailed. GameMode app_modes. Tolerant decoding everywhere: a missing new key must never fail a screen.
- Walkthrough "seen" memory: Curfew and Hot Zone rules changed, so people who saw the old walkthrough see the new one once. Sardines doesn't replay.
- ModeStore: `call` that returns a decoded value (for hot_zone_tap), and a faster poll (2 s) while a view asks for it (battle or rescue), back to 3 s otherwise.
- Stubs so all feature agents compile from the first minute: state models are owned by the feature agents.

## App, curfew-app: ios/GameNite/Curfew/**, GameNiteTests/CurfewTests.swift
Runner (jail on the map, who's in jail, rescue with progress and picking a person, safe countdown after being freed), jailed screen with the way to the jail until they arrive, hunter with no hints, tag flow wording for both onTag settings, results with rescues, walkthrough beats that match the game's actual settings (never mention hints, lanterns, shrinking or jail when they're off), demo states for each.
## App, hotzone-app: ios/GameNite/HotZone/**, GameNiteTests/HotZoneTests.swift
Map with live zones and a clock on each, faint dashed spots, vote on the map with the live map still visible (tap a spot, then the button; also reachable without the map for VoiceOver and large text), new zone moment with distance and direction, tap battle. The TAP button is at least 176 pt, stays put while the panel changes, gives a light haptic per tap, counts fast multi-finger tapping without dropping touches, and must not trigger a tab, the shield or a map gesture by accident. The bar moves instantly on your own taps and settles to the server's value smoothly. Taps are sent in batches, and lost batches are dropped, never piled up. VoiceOver: direct touch or an equivalent way to take part. Results with taps. Walkthrough. Demo states for each, including one where taps move the bar offline.
## App, organizer-app: same files as version 1 (Views/OrganizeView, StartPinPicker, EventsView, EventDetailView, NotificationsView, GameView; Data/OrganizerStore; Organize/**; OrganizerModesTests)
- Game picker: only the games, no player count and no "8 to 50". Tapping one picks it and goes back to its rules, like Sardines. Remove the player-count code (tiers, summaries, stepper) that nothing uses any more. Starting sizes: Curfew 220 m, Hot Zone 230 m.
- Curfew rules as R5-Rules: joins the hunters / goes to jail; Shrinking light, Hints and Lanterns switches, with their steppers only when on. Advice under hunters: about 1 for every 6 players, or 1 for every 4 with jail.
- Hot Zone rules as R6-Rules.
- Zone map says "spots", 5 to 10, default 6, evenly spread. Jail placement on a map for jail games: optional, starts at the start point, drag or "Move here", refuses spots the server would refuse.
- Organizer live map for the new state: live zones with clocks, battles, votes, jail and jailed players, undo tag from jail. set-up checklist texts.
- Demo states.

## Ownership
operator: migrations 19 and 20, supabase/tests/modes_test.sql, tests/local, Data/GameMode, Models, ModeStore, AppState, Walkthrough, ModeTests, this file as docs/RULES_2_SPEC.md.
curfew-server: migration 21, supabase/tests/curfew_test.sql. hotzone-server: migration 22, supabase/tests/hot_zone_test.sql. Update those tests to the new rules; keep every old check that still applies.
The operator marks tests that can't pass until a feature lands, and says which.
synthesizer: everything, including modes_full_game_test.sql, ServerRepliesTests and fixtures, README and docs.
Harness: `PGLITE_DIR=/private/tmp/claude-501/s/099303618411/scratchpad/build/pglite node supabase/tests/local/run.mjs [name|path] [-v]` from the worktree root.
Screenshots go in /private/tmp/claude-501/s/099303618411/scratchpad/build/shots2/<your key>/.
