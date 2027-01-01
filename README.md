# Paw Island

**Notch app for macOS**, by [CommonPaw](https://github.com/CommonPaw). It turns the notch into an island. Rest the pointer on it to open 17 small apps;
closed, it shows what is going on: music, a timer, a download, the next meeting.

![Home](docs/home.png)
![Now Playing](docs/now-playing.png)

**Apps:** Home, Now Playing, Lyrics, Timer, Battery, Up Next, Shelf, Clipboard, Notes, Terminal, AI Usage,
Color Picker, Keep Awake, Mirror, Downloads, Devices, Stats. Turn on only the ones you want.

## Build

Needs macOS 14 or later, Apple silicon and Xcode. There is no ready-made download yet.

```sh
git clone https://github.com/CommonPaw/paw-island.git
cd paw-island
./build.sh
open "build/Paw Island.app"
```

The script signs with your Apple Development identity if you have one, so that permissions survive rebuilds;
otherwise it signs ad hoc, and macOS may ask again after each build.

## Use

- Rest the pointer on the notch, or click it, to open. ⌃` opens the Terminal.
- The gear in the open island opens Settings; Quit is in Settings → General.
- **Several players:** Now Playing lists everything playing or paused. Click one to make it the main player.
- **Priority:** Settings → Beside the Notch sets which live activity wins the place beside the notch.
- **App menus:** the closed island never covers the menus of the app in front. When there is no room, the activity
  is hidden or shown below the notch, as you choose.
- **Videos:** the music activity is hidden while a video is on screen.

## AI Usage

A tool that is off is not read, watched or started. Only numbers are read, never prompts, replies or credentials.

| Tool | Where the numbers come from |
|---|---|
| Claude Code | Limits from Claude Code itself, once signed in; token counts from `~/.claude/projects` |
| Codex | `~/.codex/sessions` and the Codex app server |
| OpenCode | `~/.local/share/opencode/opencode.db`, read-only |
| Gemini CLI | `~/.gemini/tmp/*/chats` |
| Copilot CLI | `~/.copilot/session-state` |
| Grok | `~/.grok/sessions` and `~/.grok/agent-host/sessions` |

The Copilot and Grok formats have not been checked against real data. The Claude limits use a request that Anthropic
marks as experimental, so an update may break them.

## Permissions

Nothing is asked for at launch.

| Feature | Permission |
|---|---|
| Up Next, Home, next meeting | Calendars |
| Mirror | Camera (nothing is recorded) |
| Devices | Bluetooth |
| Downloads | Downloads folder |
| Focus sign | Full Disk Access (optional) |
| Keeping clear of app menus | Accessibility (optional) |

Data stays in `~/Library/Application Support/PawIsland`. Clipboard history is kept in memory only, except pinned items.
Lyrics are the one thing looked up online: title, artist and duration go to [LRCLIB](https://lrclib.net).

## Known limits

- Music control, brightness, headphone batteries and staying still between Spaces use private macOS APIs. A system
  update can break them, and the app cannot be on the Mac App Store.
- The recording sign means that a recorder is open, not that it is recording.
- Downloads whose browser publishes no progress show only the size received.

## Development

The look comes from [PawKit](https://github.com/CommonPaw/paw-kit), the design system shared by the CommonPaw tools. To try a change
to both, run `swift package edit paw-kit --path ../paw-kit`.

The executable inside the app takes `--selftest` (logic tests) and `--snapshot <folder>` (renders every panel with demo
data). Set `PAWISLAND_DATA_DIR` to keep test runs away from your own data.

## Credits

Terminal by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT). Lyrics by LRCLIB.
Not affiliated with Apple, Anthropic or any other company named here.

## Contributing

Issues and pull requests are welcome. See the [guide](https://github.com/CommonPaw/.github/blob/main/CONTRIBUTING.md).

## License

[MIT](LICENSE). SwiftTerm keeps its own license, in `Vendor/SwiftTerm`.
