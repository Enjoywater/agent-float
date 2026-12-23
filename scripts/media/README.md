# Native Media Tools

Prepare and capture the native app using fictional sessions and a synthetic background. Never use real sessions or the person's wallpaper. Korean assets live in `docs/media/`, English assets in `docs/media/en/`.

## Preparation Without Display Interaction

```sh
python3 scripts/media/media.py check
python3 scripts/media/media.py list
python3 scripts/media/media.py show en/hero-light
python3 scripts/media/media.py prepare
```

`prepare` builds the release executable, then assembles and signs `build/media-refresh/Agent Float Media.app`. It does not launch a GUI or capture anything. The bundle ID is `dev.enjoywater.agent-float.media`; its preferences are separate from the installed app. Do not quit, replace, or reset the installed app. Preparation metadata stays under ignored `build/`.

`shots.json` includes a language dimension: 27 Korean and 27 English entries with the same scenes. `board` entries add a fictional status command to the mixed list. Fake scene, agent, language, theme, and reply placement are fixed through environment variables. Fake mode disables real providers, navigators, and focus probes, and uses simulated reply results. Do not describe these captures as proof of actual terminal delivery.

## Static Agent Identity Images

```sh
python3 scripts/media/render-identity.py
```

This renders `docs/media/en/agent-identity-light.png` and `agent-identity-dark.png` at 1370×786 using the production `SessionListContent`, `ReplyHeader`, and `AgentBadge` SwiftUI components. It opens no windows, does not capture the display, and uses fictional sessions with no terminal locators. It compiles the renderer under ignored `build/media-refresh/identity/`. The Korean guide defines the composition; preserve its list, reply header, and side-card arrangement when refreshing the English images. Keep the Korean PNGs unchanged.

## Display-Using Operations

Tell the person immediately before starting. App windows and the synthetic backdrop can cover their display; reply operations may affect keyboard focus. If mouse or keyboard input must pause, say so and provide an estimated duration. When done, terminate only the media processes you started and tell the person they can continue.

### Automated Recording of Both Languages

```sh
python3 scripts/media/media.py prepare
python3 scripts/media/render.py                                  # every scene, about 8 minutes
python3 scripts/media/render.py hero-light.gif en/reply-body.gif  # selected scenes
python3 scripts/media/render.py --publish-only                    # copy reviewed clips to docs/media
```

Every clip is a continuous recording of the running app, converted to a looping 15fps GIF. Korean and English are recorded side by side, each on its own backdrop on the right part of the built-in display; side cards follow one at a time because they need more width. The command uses neither the mouse nor the keyboard, so the person can keep working, but the display must stay unlocked. Clips do not show a pointer.

- `recorder.swift` captures only the windows of the media app and the backdrop, identified by process. Other windows and notifications cannot appear, even when they overlap the area. One process serves both lanes because the system ends the streams of a second one.
- `backdrop.swift` draws solid colors, gradients, a fictional document, or fictional code. It covers only the recorded area and does not take focus.
- `render.py` starts the media bundle for each scene with fixed environment variables, sends `SIGUSR1/2` to expand and collapse it, and lets the app replay the reply one step at a time (`AGENT_FLOAT_OPEN_REPLY_PACE`). `AGENT_FLOAT_DEBUG_POINTER=1` keeps the real mouse from affecting the panel. These signals and variables work only with `AGENT_FLOAT_DEBUG=1`; the signals can terminate a normal app.
- A scene fails when the simulated result is missing from the app's log or an edge of the clip shows an area the backdrop does not cover, and is retried once. The NEW scenes are cut around the moment the log reports the completion.

Raw videos, logs, and unpublished clips stay under `build/media-refresh/render/`. `--publish-only` copies the clips and writes `capture-manifest.json` for each language. After recording only some scenes, the manifest still names the commit each clip was recorded from. Review every clip before committing.

### Manual Launch and Continuous Recording

```sh
python3 scripts/media/media.py launch en/reply-choice-light --open-reply
```

After startup is ready, `USR1` expands the list and opens the designated `fake-media-target` question after a delay. `USR2` collapses it. Do not send signals before the debug handlers have been installed.

`control.py` can exercise a running media reply through Orca's computer-use APIs:

```sh
python3 scripts/media/control.py reply-choice-light
```

It checks the media PID, executable, bundle, and scenario before reading a fresh accessibility tree. Verify selected values and the fake backend result, not merely command success. Never redirect this controller to real sessions.

Continuous recording is available with a screen rectangle matching the shot's output aspect ratio:

```sh
python3 scripts/media/media.py record en/hero-light --rect 100,100,460,574
python3 scripts/media/media.py convert build/media-refresh/takes/hero-light/<timestamp>
python3 scripts/media/media.py stop
```

The example coordinates must be replaced with a verified synthetic region. `record` captures for the configured duration; it does not perform the interactions. Raw video and capture metadata stay under the ignored take directory. Check actual source resolution/fps with `ffprobe`; do not assume macOS guarantees the requested frame rate. `convert` scales, applies a palette, loops, and normalizes continuous video to 15fps, without overwriting an existing converted take. It does not automatically publish to `docs/media`.

`stop` verifies the recorded media PID and executable before terminating it. It never targets the installed app.

## Review Before Publication

- Confirm agent badges and text remain readable at the displayed size.
- Check card edges, shadows, long text, all reply placements, light/dark themes, and result states.
- Ensure NEW actually appears and a success frame includes the verified fictional answer.
- Verify only synthetic content appears in every frame; remove local paths from public metadata.
- Keep originals, temporary files, and logs under ignored `build/`.
- Refresh both languages together so they show the same version of the app.

The historical [media refresh plan](../../docs/plans/2026-10-30-media-refresh.md) remains in Korean.
