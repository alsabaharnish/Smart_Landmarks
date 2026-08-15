================================================================================
CSE 489: Mobile Application Development — Lab Exam
Smart Geo-Tagged Landmarks
================================================================================

Student key : 23101437
Platform    : Flutter (Dart), built and tested as an Android application
Backend     : https://labs.anontech.info/cse489/exm3/api.php  (faculty-provided)


--------------------------------------------------------------------------------
1. PROJECT OVERVIEW
--------------------------------------------------------------------------------

An Android app that reads Smart Geo-Tagged Landmarks from the faculty API and
lets the user browse them on a map and in a list, record a visit from their
current GPS position, watch the server's asynchronous distance calculation
resolve, and keep using the app with no internet connection at all.

The app is written in Flutter and ships as an Android APK. Where the assignment
names an Android SDK component, the project uses the direct equivalent:

    Assignment names          This project uses
    ------------------------  ----------------------------------------------
    WorkManager               package:workmanager — a Flutter wrapper around
                              androidx.work. Real WorkManager jobs, with real
                              Constraints and BackoffPolicy, registered from
                              Dart. Not a Thread or Timer loop.
    Room                      package:sqflite — the same SQLite database, with
                              a hand-written schema and DAO layer.
    Retrofit                  package:http, wrapped in a typed LandmarkApi
                              class that owns every endpoint.
    Google Maps / OSM         package:flutter_map with OpenStreetMap tiles.
                              OSM is listed as an accepted option in the
                              assignment and needs no billing-enabled key, so
                              the project builds from a clean clone.

Repository layout follows the required structure:

    project-root/
    ├── app/            the entire Flutter application (lib/, android/,
    │                   pubspec.yaml, test/ ...). In a native Android project
    │                   `app/` is the Gradle module; here it holds the whole
    │                   Flutter project, which is the equivalent "application
    │                   codebase". Build output is git-ignored.
    ├── README.txt
    └── Ai_usage.txt

Build and run — note the `cd app` first:

    cd app
    flutter pub get
    flutter run                       # on a connected device or emulator
    flutter build apk --release       # app/build/app/outputs/flutter-apk/

The API key lives in exactly one place: app/lib/core/config.dart.


--------------------------------------------------------------------------------
2. FEATURES IMPLEMENTED
--------------------------------------------------------------------------------

All ten core functional requirements are implemented.

1. Landmarks display
   Fetched from the API into SQLite and rendered with title, image and score.
   Every field is parsed through coercing helpers, because the live API is
   loose about types (see "Challenges" below).

2. Map view
   OpenStreetMap tiles, opening centred on Bangladesh (23.685, 90.356). Every
   landmark is a marker; tapping one opens a detail sheet. Marker fill colour
   encodes the score on a red -> amber -> green ramp, with a legend showing
   the range currently on screen.

3. Visit feature
   Gets a GPS fix, POSTs visit_landmark, receives a job_id, and then polls
   get_job_status in a WorkManager job until the status flips to done. The
   distance is shown in the sheet and in Activity when it arrives. The UI
   thread is never blocked and never assumes the distance is in the
   visit_landmark response.

4. Landmarks list
   Title, score and image per row. Sorting by score (both directions), by title
   and by visit count. Filtering by a minimum score, plus a title search.

5. Activity screen
   Visit history from the local database: landmark name, visit time, distance,
   and the live state of anything still queued or processing.

6. Add landmark
   Title, latitude, longitude and an optional image. GPS is fetched
   automatically when the form opens and can be re-fetched on demand. The
   request is sent as multipart/form-data.

7. Soft delete handling
   Deleted landmarks are hidden immediately and never reappear in any list. The
   Manage tab also keeps a local record of what this device deleted so Restore
   is possible — the API stops returning deleted rows entirely, so without that
   record their ids would be unrecoverable from the app.

8. Offline support
   Full read access offline from the SQLite cache, including images. Visits
   made offline are queued and sync automatically when connectivity returns.

9. Error handling
   Successes are SnackBars, failures the user triggered are dialogs they must
   acknowledge. A rejected key, a missing job, a dropped connection and a
   malformed response each produce a distinct, actionable message.
   Background failures need a different channel, because there is no dialog to
   attach them to: a failed refresh raises a dismissible banner across the top
   of every tab, with a Retry action. Without it a 403 from a wrong or expired
   key looks exactly like "there are simply no landmarks" — an empty screen and
   no explanation. The banner is suppressed while offline, since the offline
   banner already accounts for that case.

10. Background job queue
    One WorkManager mechanism drains the offline visit queue and polls pending
    jobs. Details in section 5.

UI: bottom navigation with the four required tabs — Map, Landmarks, Activity,
Add/View.


--------------------------------------------------------------------------------
3. API USAGE
--------------------------------------------------------------------------------

All six actions are used. Every request carries ?key=<student key>; the key is
attached centrally in LandmarkApi._uri() so it cannot be omitted by accident.

  GET  ?action=get_landmarks
       Full active list. Written straight into the SQLite cache.

  POST ?action=visit_landmark                       Content-Type: application/json
       Body: {landmark_id, user_lat, user_lon}
       Returns {job_id, status:"pending"}. Deliberately NOT treated as the
       result — the distance is not in this response.

  GET  ?action=get_job_status&job_id=<id>
       Polled from the background worker until status is "done" (then distance
       is recorded) or "failed" (then the error is surfaced).

  POST ?action=create_landmark                      multipart/form-data
       Fields: title, lat, lon, image (optional file).
       Multipart is mandatory: the server reads the upload from PHP's $_FILES,
       which is empty for a raw JSON body.

  POST ?action=delete_landmark                      form-urlencoded, id=<id>
  POST ?action=restore_landmark                     form-urlencoded, id=<id>

Observed error responses, all handled:

  403 {"error":"invalid_or_expired_key"}   Terminal. Never retried — retrying a
                                           rejected key just wastes battery and
                                           hides the real problem. Surfaced with
                                           a message naming the config file.
  404 {"error":"job_not_found"}            Terminal for that visit row.
  400                                      Missing required fields.
  Transport failure                        Treated as transient: retried with
                                           backoff, and the request stays queued.


--------------------------------------------------------------------------------
4. OFFLINE STRATEGY
--------------------------------------------------------------------------------

The design rule is that the UI never reads the network. It reads SQLite. The
network's only job is to write into SQLite.

    API  ---writes--->  SQLite  ---reads--->  UI

That single inversion is what makes offline support fall out rather than being
bolted on. There is no "offline mode" branch anywhere in the UI code, because
being offline changes nothing about how a screen gets its data — only how fresh
that data happens to be.

Reads
  Landmarks are cached in the `landmarks` table on every successful fetch. On a
  cold start the app renders from cache first and only then goes to the network,
  so content appears immediately even with no connection. Images use
  CachedNetworkImage, which persists to disk, so photos survive offline too —
  Image.network's in-memory cache would not.

Writes
  A visit is written to the `visits` table before any network call is attempted,
  so a tap is never lost. The row starts as `queued`. Whether there is a
  connection decides only how quickly it leaves that state.

The outbox
  `visits` is both the history table and the outbox. A row walks:

      queued  --(visit_landmark accepted)-->  pending
      pending --(get_job_status == done)  -->  done
      any     --(403 / 404 / retries out) -->  failed

  A `queued` row needs sending; a `pending` row needs polling. To the background
  worker both are simply "unsettled", which is why one pass over one table
  satisfies both requirement 8 and requirement 10.

Sync trigger
  Three things start a sync: creating a visit, connectivity returning (via
  connectivity_plus), and the 15-minute periodic WorkManager task. All the
  scheduled work carries NetworkType.connected, so WorkManager itself holds the
  job until the device is actually online — the queue drains on reconnect
  without the app having to be running.

What is not queued
  Creating a landmark requires a connection, and the UI says so plainly rather
  than pretending otherwise. Queuing a multipart image upload would mean copying
  the picked file into app storage and managing its lifetime; that is real work
  the assignment does not ask for, and silently accepting a create that might
  fail hours later would be worse than an honest message.


--------------------------------------------------------------------------------
5. ARCHITECTURE USED
--------------------------------------------------------------------------------

Repository pattern with a single source of truth, which is the structure the
assignment's closing tip recommends.

    app/lib/
      core/
        config.dart              API key, base URL, map centre, backoff schedule
        location_service.dart    GPS with permission handling and a last-known
                                 fallback
      models/
        landmark.dart            + the type-coercion helpers
        visit_job.dart           one get_job_status response
        visit.dart               a local visit row and its state machine
      data/
        api/landmark_api.dart    all six endpoints, typed, with ApiException
        db/app_database.dart     sqflite schema + DAO; the source of truth
        repository/
          landmark_repository.dart   ChangeNotifier the whole UI observes
      workers/
        sync_engine.dart         the background logic, pure Dart, no Flutter
        sync_worker.dart         WorkManager registration + callback dispatcher
      ui/
        home_shell.dart          bottom navigation, four tabs
        map_screen.dart          flutter_map + score-coloured markers
        landmarks_screen.dart    list, sort, min-score filter, search
        activity_screen.dart     visit history and live sync state
        manage_screen.dart       add form + soft delete / restore
        landmark_detail_sheet.dart   shared detail view, owns the visit flow
        score_palette.dart       the score -> colour scale
        widgets/feedback.dart    SnackBar / dialog helpers, offline banner

State management is provider + ChangeNotifier. The repository is the only thing
the widgets talk to.

Background work (requirement 10)

  Two WorkManager registrations, because they solve different problems:

  - A self-re-arming one-off task. Android's periodic work has a hard 15-minute
    floor, which is far too slow for a job that resolves in a few seconds. So
    after each pass, if anything is still unsettled, the worker enqueues the
    next one-off with a delay drawn from a backoff schedule (5s, 10s, 20s, 45s,
    2m, 5m, 15m). Fast when the job is about to resolve, quiet when it is not.
    ExistingWorkPolicy.replace means a burst of visits collapses into one piece
    of scheduled work instead of a pile-up.

  - A 15-minute periodic task as a safety net, so a broken chain or a long
    offline stretch still gets picked up. Both carry NetworkType.connected and
    an exponential BackoffPolicy.

  sync_engine.dart holds the actual logic and imports nothing from Flutter, so
  it runs identically in the WorkManager isolate and in a plain Dart test.

  Note on isolates: the worker runs in a separate Dart isolate and opens its own
  connection to the same database file. To notice results it commits, the UI
  re-reads the cache every two seconds while anything is unsettled and stops as
  soon as the queue is empty. That is a local database read, not a network poll
  — every get_job_status call stays in the worker, where the assignment requires
  it.

Testing
  app/test/models_test.dart covers the JSON parsing, which is the layer most
  likely to break silently against live data.
  app/test/sync_engine_test.dart drives the queued -> pending -> done path, the
  offline path, and the terminal-error path against a fake API, with no
  emulator or network needed.

  19 tests, all passing (`cd app && flutter test`). `flutter analyze` is clean.

Verified on device
  The following were exercised on an Android emulator (Pixel 9 Pro XL, API 36)
  running the release APK, against the live backend:

    - Map centred on Bangladesh with score-coloured markers and a legend.
    - A visit to Cox's Bazar Sea Beach: the app showed "Job #187 processing",
      then "Distance: 308.22 km". The server independently reported
      {"job_id":187,"status":"done","distance":308215.61525527} and the
      landmark's visit_count moved 32 -> 33. A second visit to a nearby
      landmark returned 971 m, matching the emulator's GPS position.
    - Offline: with airplane mode on, the cached list and cached images still
      rendered, and a new visit was held as "Queued — waiting for a
      connection". On restoring the network the worker logged
      `remaining=1` then `resolved=1 remaining=0` nine seconds later, and the
      distance appeared without any user action.
    - Add landmark: GPS auto-filled 23.780598 / 90.419300 and the created
      landmark appeared server-side with those exact coordinates.
    - Soft delete removed it from the API listing (26 -> 25 active) and Restore
      brought it back (25 -> 26).


--------------------------------------------------------------------------------
6. CHALLENGES FACED
--------------------------------------------------------------------------------

Scores are large negative numbers, so score colouring nearly broke.
  The obvious reading of "marker colour should reflect score (low -> high)" is
  fixed bands. Against the live API that produces one uniform colour: real
  scores run from about -89,000 to -1,550,000, because the server penalises
  distance and many recorded visits were made from thousands of kilometres away
  (several rows sit at Mountain View's default emulator coordinates). A
  straight min/max stretch was not much better — a single extreme outlier
  compressed everything else into one end of the ramp. The fix was to colour by
  rank: a landmark's position in the sorted order of scores decides its colour,
  so the full ramp is always used whatever numbers the server produces this
  semester. The same reasoning drives the minimum-score filter, whose slider
  spans the observed data range instead of a hard-coded 0-100 that would have
  sat entirely above every real score.

The API's types are not stable.
  create_landmark returns its id as a string ({"id":"40"}), image is sometimes
  "" rather than null, and numeric fields have arrived as both numbers and
  strings. A direct cast would have thrown at runtime on real data, so every
  field goes through asInt/asDouble/asBool helpers, and the empty-string image
  case is folded into "no image" in one place.

Polling fast enough without cheating.
  The requirement explicitly rules out a Thread or Timer loop, but WorkManager's
  periodic minimum is 15 minutes and a visit job resolves in seconds. Chained,
  self-re-arming one-off tasks with an increasing delay turned out to be the
  honest answer: still real WorkManager, still constrained, still surviving
  process death, but responsive on a seconds scale.

The background isolate was quietly disabling its own safety net.
  Dart statics are per-isolate, so the WorkManager worker starts with a fresh
  copy of the scheduler's "already initialised" flag. Each time the worker
  re-armed itself it therefore re-ran initialisation, which re-registered the
  15-minute periodic task with ExistingPeriodicWorkPolicy.update and pushed its
  next run another 15 minutes into the future. The chained one-off tasks hid
  the damage in normal use; the periodic task only matters when that chain is
  broken, which is exactly the case it was no longer covering. The worker now
  marks itself as running in the background isolate and skips initialisation
  there, since the plugin is already initialised natively on that side.

Restore had nothing to act on.
  delete_landmark is a soft delete and restore_landmark takes an id — but a
  deleted landmark disappears from get_landmarks, so after deleting one the app
  had no way to name or find it again. A small deleted_landmarks table records
  what this device deleted, which makes Restore a real, usable feature instead
  of an endpoint with no route to it.

Distinguishing "offline" from "the server said no".
  Both surface as a failed request, but they need opposite handling: a dropped
  connection should queue and retry, while a 403 on the key will fail
  identically forever. ApiException carries the HTTP status (with 0 reserved for
  "never reached the server") so the retry policy can tell them apart, and a
  rejected key fails fast with a message that names the file to fix.

Two isolates, one database.
  Results written by the background worker did not appear in the UI, because the
  worker runs in its own isolate with its own database connection and no shared
  memory. Rather than reach for a heavier cross-isolate channel, the UI simply
  re-reads its own local cache on a short interval while work is outstanding —
  cheap, no network involved, and it stops on its own once the queue drains.
