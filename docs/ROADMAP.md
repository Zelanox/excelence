# Excelence roadmap

Kept in step with what is built. "Delivered" means written and sent, not yet confirmed by a run on Zelium's machine.

## Verified on his machine
- UI round B3 (File menu actions, friendly errors, "No document open" screen) and the greyed menu placeholders: visuals checked by hand, tests passed except one (fixed above).
- Collaboration backend (stable ids, ops, op log, live layer), live cell edits between devices, "who is here".
- Phase 5b-4 (incoming cell changes applied directly), 4f (server save scheduler).
- UI round A: toolbar scrolls sideways, Font button icon-only below 600 px (checked on an Android phone).
- UI round B1 (backend save-as / rename-open / delete-open) and B2 (client methods).
- Android over Wi-Fi works (APK built with `--dart-define=API_BASE_URL=...`).

## Delivered, waiting for test results
- Offline Whisper speech to text for PC (toolbar microphone, Tools menu item, Ctrl+Shift+M, and voice search). The multilingual small model supports Arabic, is downloaded once on first use (~460 MB), and audio is transcribed on-device. Arabic is the default recognition language. Dictated text lands in the cell editor; Enter keeps it, Esc discards it. Targets Windows and macOS; declines while a cell is already being edited (Windows voice typing, Win+H, works inside the editor). Live recognition still needs verification on the target machine.
- Fix: opening a document from the "No document open" screen now shows the spinner.
- Test fix: `test_runner_refuses_to_listen_on_the_network_without_a_token` now runs in an empty temporary folder, so a real `excelence.env` or a running background server cannot change its result (backend 565 passed, Flutter 344 passed on his machine).
- Updater phase 1 (server): `excelence-server publish-update` / `update-status`, `GET /updates/manifest`, `GET /updates/files/<name>`, manifest with per-platform entries and SHA-256. 30 new tests in `backend/tests/test_updates.py`; the 4 route tests need FastAPI, so they have only run on his machine once he runs them. Phase 2a (app core) passes on his machine (365 tests). Phase 2b (dialog, Help > Check for updates, quiet check) and 2c (Windows install script) are written but NOT yet run (the sandbox has no Flutter or Windows); needs `flutter test` and the manual list in `docs/UI_REQUIREMENTS.md` H2. Next: phase 3 (Android). Requirements: `docs/UI_REQUIREMENTS.md` section H; how to publish: `docs/UPDATES.md`.

## Current focus: UI round C3 - borders
Per-side thin/medium/none borders and colors are implemented in the style model, grid rendering, toolbar presets, and XLSX persistence. All, outer, no, thin, and medium border actions apply as one undoable edit; outer edges are mirrored onto neighboring cells. Local rendering, style reset/merge, XLSX round-trip, collaboration validation, and API style-patch handling have focused tests. Formatting-operation broadcast to other users and the 100k-bordered-cell benchmark remain follow-ups; mobile UX still awaits real-device verification.

## After mobile UX, in order
1. **UI round C1 - alignment and manual row height**, **C2 number format**, and local **C3 borders** delivered; wrap and auto-fit remain deferred. Border-operation broadcast remains in phase 5b-6, and the 100k-cell performance check is still open. Requirements: `docs/UI_REQUIREMENTS.md`.
<<<<<<< HEAD
2. **Boot-time autostart** (`autostart on --at-boot`) is written and tested with a fake Task Scheduler, but NOT yet run on Windows; check it with the list in `docs/BACKGROUND_SERVER.md` (step 8) and requirements section I.
3. Phase 5b-5: stable-ID live ops are now used for row/column insert, delete and rename, column widths, and sheet add/delete/rename. Incoming structural batches still refresh the sheet from the server; row-height and add-row-with-value still use legacy requests. Next: apply structural batches directly and move active-sheet selection per person instead of sharing it.
4. Phase 5b-6: send and apply formatting ops in the app.
5. Ops record the values they replaced (needed before per-user undo).
=======
2. Phase 5b-5: stable-ID live ops are now used for row/column insert, delete and rename, column widths, and sheet add/delete/rename. Incoming structural batches still refresh the sheet from the server; row-height and add-row-with-value still use legacy requests. Next: apply structural batches directly and move active-sheet selection per person instead of sharing it.
3. Phase 5b-6: send and apply formatting ops in the app.
4. Ops record the values they replaced (needed before per-user undo).
>>>>>>> e0c74bbe388b003fe2365d68c7e3f1f546695bac

## Open decisions
- ~~A Server address field in Settings~~ - decided and built (see docs/UI_REQUIREMENTS.md, section E): address and token are entered in the app, kept on the device, no localhost default; server defaults to 0.0.0.0 and refuses to start without a token.
- Run the benchmark again with lxml installed (`benchmarks/benchmark_backend.py`) and report the 10k / 100k open times.
- Edits made while a device was offline were seen to arrive once it came back online. Unplanned; needs a proper test (conflicts, order, large batches) before it is relied on.

## Planned menu items (greyed out until built)
File: Import, Download as, Print. Edit: Find and replace, Select all, Clear formatting. View: Freeze rows and columns, Show gridlines, Zoom, Full screen. Insert: Chart, Image, Link, Comment. Data: Sort range, Create a filter, Data validation, Remove duplicates. Tools: Speech to text, Spell check. Help: Keyboard shortcuts, About.

Undo, Redo, Cut, Copy and Paste already work from the keyboard; wiring them into the Edit menu is a small later task.

## After the current version is released
Requirements are written before any of these are built.

**PC**
- Speech to text improvements: choice of language (Arabic), dictating while a cell is being edited, live partial text. (The first version is delivered; mobile keyboards already offer dictation, revisit later.)

**Mobile**
- Selection: touch range selection uses long-press and drag so ordinary one-finger swipes remain available for scrolling. Mouse and touch range drags auto-scroll when held near the grid edges. Needs real-device verification.
- Row/column and sheet actions: long-press opens the existing action menu; sheet tabs and Add sheet have larger touch targets. Needs real-device verification.
- Toolbar controls and top menus have larger touch targets on Android/iOS. The mobile status bar prioritizes save state, a larger quick-add-row field, and a compact live indicator; sheet name is already shown by the tabs, so zoom text is omitted from this narrow layout.
- The mobile-focused menu, toolbar, and status bar need real-device verification.

## Later
- Per-user undo through inverse operations (phase 6).
- Accounts, permissions, HTTPS (phase 7).
- **Find server on the network** (requirements F): built, waiting for a real-network test. **Offline editing** (requirements G, phases 1-4): confirmed, after the first packaged release; needs the server prerequisites listed there first.
- PyInstaller build never run.

## Known issues deferred (not started)
The Open dialog overflows with a long error and shows raw server HTML; every edit rewrites the whole worksheet at ~20k rows; text wrapping and automatic row-height fitting are not implemented; the font menu needs internet; the shared token is compiled into the client; last-opened document and preferences are stored server-wide; a sheet with no rows or a search with no matches shows the loading spinner.
